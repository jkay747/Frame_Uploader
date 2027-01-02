import Foundation
import ImageIO
import os
import UniformTypeIdentifiers

/// Where the PixtureFrame party service lives (the pixtureframe Supabase project). The publishable key is meant to be
/// public: row level security decides what each signed-in account can do.
enum PartyCloudConfig {
    static let supabaseURL = "https://pqhivowrzdzwxxfhclqn.supabase.co"
    static let publishableKey = "sb_publishable_sVLNlqabNpEMcMf5nwXYoA_2RaUDLoU"
    /// The guest page (site/party, served by Cloudflare Pages at pixtureframe.com).
    static let guestPageURL = "https://pixtureframe.com/party/"
    /// Where the link in a sign-in email lands. The Mac signs in with the code, so this page tells anyone who
    /// tapped the link (often on a phone) to type the code into PixtureFrame instead, and can send a new one.
    static let signInLinkURL = "https://pixtureframe.com/signin/"

    static var isConfigured: Bool { !supabaseURL.contains("YOUR-PROJECT") && !publishableKey.hasPrefix("YOUR-") }
}

struct CloudParty: Codable, Equatable, Sendable {
    var id: String
    var code: String
    var name: String
    var uploadsOpen: Bool
}

struct CloudGuest: Codable, Identifiable, Hashable, Sendable {
    var userID: String
    var name: String
    var email: String
    var wantsLink: Bool
    var id: String { userID }
}

enum PartyCloudError: LocalizedError {
    case notConfigured
    case signedOut
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return String(localized: "The PixtureFrame party service isn't set up in this build yet.")
        case .signedOut: return String(localized: "Sign in to your PixtureFrame account first.")
        case .server(let message): return message
        }
    }
}

/// The PixtureFrame account (email code sign-in), and the requests other cloud features make with it. A party
/// link (pixtureframe://party/<code>) opens any party you belong to with its photos in the list. The party a
/// location hosts is in `LocationParty`.
///
/// The refresh token is kept in the Keychain; who is signed in, in party-cloud.json.
@MainActor
final class PartyCloud: ObservableObject {
    static let shared = PartyCloud()

    @Published private(set) var email: String?
    @Published private(set) var isBusy = false
    @Published var problem: String?

    var isSignedIn: Bool { email != nil }

    private(set) var userID: String?
    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "party-cloud")

    private static let refreshAccount = "partyCloudRefreshToken"
    private static let fileURL = AppSupport.directory.appendingPathComponent("party-cloud.json")

    private struct Saved: Codable {
        var email: String?
        var userID: String?
    }

    init() {
        // The party used to be in the same file; each location takes its copy before it's written again.
        LocationFiles.copyAppWideSetupIfNeeded()
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data),
           Keychain.read(Self.refreshAccount) != nil {
            email = saved.email
            userID = saved.userID
        }
    }

    private func save() {
        let saved = Saved(email: email, userID: userID)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    // MARK: - Signing in

    func sendCode(to email: String) async {
        await run {
            let redirect = PartyCloudConfig.signInLinkURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            _ = try await self.call("POST", "/auth/v1/otp?redirect_to=" + redirect, body: ["email": email, "create_user": true], authorized: false)
        }
    }

    func verify(email: String, code: String) async {
        await run {
            do {
                let reply = try await self.call("POST", "/auth/v1/verify", body: ["type": "email", "email": email, "token": code], authorized: false)
                try self.takeSession(reply)
                Task { await AccountPurchases.shared.sync() }
            } catch PartyCloudError.server(let message) where message.range(of: "expired|invalid", options: [.regularExpression, .caseInsensitive]) != nil {
                throw PartyCloudError.server(String(localized: "That code has expired or was already used. Tapping the link in the email (on a phone, say) uses up the code. Click Send a New Code and type the new code here."))
            }
        }
    }

    func signOut() {
        Guests.shared.leaveCloudParties()
        Keychain.delete(Self.refreshAccount)
        email = nil
        userID = nil
        accessToken = nil
        save()
        RemoteFrames.shared.forget()
        Task { await AccountPurchases.shared.sync() }
    }

    /// Deletes the account and everything stored with it, then signs out here. Returns whether it's gone;
    /// if not, `problem` says why and the account can be deleted again.
    func deleteAccount() async -> Bool {
        var deleted = false
        await run {
            // The service deletes as many files as fit in one request, and says if there are more.
            for _ in 0..<200 where !deleted {
                let reply = try await self.call("POST", "/functions/v1/delete-account", body: [:])
                deleted = (reply as? [String: Any])?["deleted"] as? Bool ?? false
            }
            guard deleted else {
                throw PartyCloudError.server(String(localized: "Your account isn't completely deleted yet. Click Delete Account again to finish."))
            }
        }
        guard deleted else { return false }
        if HubService.shared.isOn { HubService.shared.turnOff() }
        signOut()
        // The guest page's QR code led to a party that's gone.
        await Guests.shared.syncParties()
        return true
    }

    private func takeSession(_ reply: Any) throws {
        guard let json = reply as? [String: Any],
              let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String
        else {
            throw PartyCloudError.server(String(localized: "The sign-in answer couldn't be read."))
        }
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        accessToken = access
        accessExpiry = Date().addingTimeInterval(expiresIn - 60)
        Keychain.write(refresh, account: Self.refreshAccount)
        if let user = json["user"] as? [String: Any] {
            userID = user["id"] as? String
            email = user["email"] as? String
        }
        save()
    }

    /// A renewal in progress. The refresh token works once, so everyone who needs a new session waits for the same one.
    private var renewal: Task<String, Error>?

    private func validToken() async throws -> String {
        if let accessToken, Date() < accessExpiry { return accessToken }
        if let renewal { return try await renewal.value }
        let task = Task { try await renewSession() }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private func renewSession() async throws -> String {
        guard let refresh = Keychain.read(Self.refreshAccount) else { throw PartyCloudError.signedOut }
        let reply = try await call("POST", "/auth/v1/token?grant_type=refresh_token", body: ["refresh_token": refresh], authorized: false)
        try takeSession(reply)
        guard let accessToken else { throw PartyCloudError.signedOut }
        return accessToken
    }

    /// A signed-in token and the account's ID, for other cloud features (the frame web feed).
    func session() async throws -> (token: String, userID: String) {
        guard PartyCloudConfig.isConfigured else { throw PartyCloudError.notConfigured }
        let token = try await validToken()
        guard let userID else { throw PartyCloudError.signedOut }
        return (token, userID)
    }

    // MARK: - Opening a party link

    func photoRows(_ party: CloudParty) async throws -> [[String: Any]] {
        let reply = try await call("GET", "/rest/v1/party_photos?party_id=eq.\(party.id)&hidden=eq.false&select=id,storage_path,uploader_id&order=created_at")
        return reply as? [[String: Any]] ?? []
    }

    /// Joins the party with this code and downloads its photos, for the main list.
    func openParty(code: String) async -> (name: String, urls: [URL])? {
        var result: (String, [URL])?
        await run {
            let reply = try await self.call("POST", "/rest/v1/rpc/join_party", body: ["party_code": code.lowercased(), "guest_name": ""])
            guard let row = (reply as? [[String: Any]])?.first, let party = Self.party(from: row) else {
                throw PartyCloudError.server(String(localized: "No party with that code."))
            }
            let folder = AppSupport.directory.appendingPathComponent("Party Downloads/\(party.code)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var urls: [URL] = []
            for row in try await self.photoRows(party) {
                guard let id = row["id"] as? String, let path = row["storage_path"] as? String else { continue }
                let existing = folder.appendingPathComponent(id + ".jpg")
                if !FileManager.default.fileExists(atPath: existing.path) {
                    let data = try await self.download(path)
                    try data.write(to: existing, options: .atomic)
                }
                urls.append(existing)
            }
            result = (party.name, urls)
        }
        return result.map { (name: $0.0, urls: $0.1) }
    }

    // MARK: - Requests

    func run(_ work: () async throws -> Void) async {
        guard PartyCloudConfig.isConfigured else {
            problem = PartyCloudError.notConfigured.localizedDescription
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await work()
            problem = nil
        } catch {
            problem = error.localizedDescription
            log.error("Party cloud: \(error.localizedDescription, privacy: .public)")
        }
    }

    func download(_ path: String) async throws -> Data {
        let token = try await validToken()
        var request = URLRequest(url: URL(string: PartyCloudConfig.supabaseURL + "/storage/v1/object/authenticated/party-photos/" + path)!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(PartyCloudConfig.publishableKey, forHTTPHeaderField: "apikey")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PartyCloudError.server(String(localized: "A party photo didn't download.")) }
        return data
    }

    /// Deletes every file under a folder in one of the cloud's buckets, folders inside it too. Returns how many went.
    @discardableResult
    func deleteFolder(_ folder: String, in bucket: String) async throws -> Int {
        var deleted = 0
        while true {
            // What's deleted leaves the list, so each round starts at the top.
            let reply = try await call("POST", "/storage/v1/object/list/\(bucket)", body: ["prefix": folder, "limit": 1000, "offset": 0])
            let entries = reply as? [[String: Any]] ?? []
            guard !entries.isEmpty else { return deleted }
            var files: [String] = []
            var removed = 0
            for entry in entries {
                guard let name = entry["name"] as? String else { continue }
                // A folder has no ID of its own.
                if entry["id"] is String {
                    files.append("\(folder)/\(name)")
                } else {
                    removed += try await deleteFolder("\(folder)/\(name)", in: bucket)
                }
            }
            if !files.isEmpty {
                let gone = try await call("DELETE", "/storage/v1/object/\(bucket)", body: ["prefixes": files])
                removed += (gone as? [Any])?.count ?? 0
            }
            guard removed > 0 else {
                throw PartyCloudError.server(String(localized: "The PixtureFrame cloud didn't delete every picture. Try again in a minute."))
            }
            deleted += removed
        }
    }

    /// Also used by hub mode (`HubCloud`).
    @discardableResult
    func call(
        _ method: String,
        _ path: String,
        body: [String: Any]? = nil,
        data: Data? = nil,
        contentType: String = "application/json",
        prefer: String? = nil,
        authorized: Bool = true
    ) async throws -> Any {
        var request = URLRequest(url: URL(string: PartyCloudConfig.supabaseURL + path)!, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue(PartyCloudConfig.publishableKey, forHTTPHeaderField: "apikey")
        if authorized {
            let token = try await validToken()
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let prefer { request.setValue(prefer, forHTTPHeaderField: "Prefer") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let data {
            request.httpBody = data
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        let (reply, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json: Any = reply.isEmpty ? [String: Any]() : ((try? JSONSerialization.jsonObject(with: reply)) ?? [String: Any]())
        guard (200..<300).contains(status) else {
            let info = json as? [String: Any]
            let message = ["msg", "message", "error_description", "error"].compactMap { info?[$0] as? String }.first
            throw PartyCloudError.server(message ?? String(localized: "The party service answered with error \(status)."))
        }
        return json
    }

    static func party(from row: [String: Any]) -> CloudParty? {
        guard let id = row["id"] as? String, let code = row["code"] as? String else { return nil }
        return CloudParty(id: id, code: code, name: row["name"] as? String ?? PartyUploads.defaultPartyName, uploadsOpen: row["uploads_open"] as? Bool ?? true)
    }
}

/// The cloud party one location hosts: guests anywhere sign up on the guest page and add photos; this Mac puts
/// them on that location's TVs, uploads the host's own party photos so guests see them too, and asks the service
/// to email guests the links afterwards. Saved in the location's party-cloud.json.
@MainActor
final class LocationParty: ObservableObject {
    let locationID: UUID
    private let guest: GuestMode
    /// Set right after both are made.
    weak var uploads: PartyUploads?

    @Published private(set) var party: CloudParty?
    @Published private(set) var guests: [CloudGuest] = []
    @Published private(set) var photoCount = 0
    /// What went wrong the last time guests' photos were fetched.
    @Published private(set) var problem: String?

    private var importedPhotoIDs: Set<String> = []
    private var uploadedKeys: Set<String> = []
    private var pollTask: Task<Void, Never>?
    private var account: PartyCloud { .shared }

    private struct Saved: Codable {
        var party: CloudParty?
        var importedPhotoIDs: Set<String>
        var uploadedKeys: Set<String>
    }

    init(locationID: UUID, guest: GuestMode) {
        self.locationID = locationID
        self.guest = guest
        guard let data = try? Data(contentsOf: LocationFiles.url(LocationFiles.partyCloud, at: locationID)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data)
        else { return }
        party = saved.party
        importedPhotoIDs = saved.importedPhotoIDs
        uploadedKeys = saved.uploadedKeys
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(party: party, importedPhotoIDs: importedPhotoIDs, uploadedKeys: uploadedKeys)) else { return }
        LocationFiles.write(data, LocationFiles.partyCloud, at: locationID)
    }

    /// The guest page link for the QR code.
    var guestLink: URL? {
        party.flatMap { URL(string: PartyCloudConfig.guestPageURL + "?p=" + $0.code) }
    }

    // MARK: - Hosting a party

    func startParty(named name: String) async {
        // Only for starting one: a party that's under way carries on, whatever happens to the plan.
        guard CloudAccess.isActive else {
            account.problem = CloudAccess.isNeededMessage
            return
        }
        await account.run {
            let code = String((0..<8).map { _ in Array("abcdefghjkmnpqrstuvwxyz23456789").randomElement()! })
            let reply = try await account.call("POST", "/rest/v1/parties", body: ["code": code, "name": name], prefer: "return=representation")
            guard let row = (reply as? [[String: Any]])?.first, let party = PartyCloud.party(from: row) else {
                throw PartyCloudError.server(String(localized: "The party couldn't be created."))
            }
            self.party = party
            self.importedPhotoIDs = []
            self.uploadedKeys = []
            self.save()
        }
        startPolling()
    }

    /// Deletes the party for everyone: its photos, its guest list and its link. Returns whether it's gone;
    /// if not, the account's `problem` says why and the party is still here to delete again.
    func deleteParty() async -> Bool {
        guard let id = party?.id else { return true }
        let running = pollTask
        stopPolling()
        await running?.value
        var deleted = false
        await account.run {
            // So no guest adds a photo while the others are going.
            _ = try await account.call("PATCH", "/rest/v1/parties?id=eq.\(id)", body: ["uploads_open": false])
            self.party?.uploadsOpen = false
            try await account.deleteFolder(id, in: "party-photos")
            _ = try await account.call("DELETE", "/rest/v1/parties?id=eq.\(id)")
            deleted = true
        }
        if deleted { leaveParty() } else { save() }
        return deleted
    }

    /// Forgets the party on this Mac. It stays in the service so guests keep their link, until the service
    /// deletes it 12 months after its last photo.
    func leaveParty() {
        stopPolling()
        party = nil
        guests = []
        photoCount = 0
        save()
    }

    func setUploadsOpen(_ open: Bool) async {
        guard let id = party?.id else { return }
        await account.run {
            _ = try await account.call("PATCH", "/rest/v1/parties?id=eq.\(id)", body: ["uploads_open": open])
            self.party?.uploadsOpen = open
            self.save()
        }
    }

    private static let guestPhotoName = String(localized: "Guest photo", comment: "A photo a party guest sent, followed by its number")

    /// Photos from guests are already in the party, so they aren't uploaded to it again. The English name is
    /// checked too, in case the app's language changed since they came in.
    private static func isFromGuest(_ name: String) -> Bool {
        name.hasPrefix(guestPhotoName) || name.hasPrefix("Guest photo")
    }

    func emailGuests(message: String) async -> String {
        guard let id = party?.id else { return String(localized: "Start a cloud party first.") }
        var result = ""
        await account.run {
            let reply = try await account.call("POST", "/functions/v1/party-email", body: ["party_id": id, "message": message])
            let sent = ((reply as? [String: Any])?["sent"] as? Int) ?? 0
            result = sent == 0 ? String(localized: "No guest asked for the link yet.") : String(localized: "Emailed \(sent) guests.")
        }
        return account.problem ?? result
    }

    // MARK: - Keeping the TV and the service in step

    /// While a cloud party is on and the TVs are in Party mode: every 20 seconds, new guest photos
    /// come down and go up on the TVs, and the host's own party photos go up to the service.
    func startPolling() {
        guard pollTask == nil, party != nil, PartyCloudConfig.isConfigured else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncOnce()
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func syncOnce() async {
        guard let party, account.isSignedIn else { return }
        do {
            try await downloadNewGuestPhotos(party)
            try await uploadHostPhotos(party)
            let guestRows = try await account.call("GET", "/rest/v1/party_guests?party_id=eq.\(party.id)&select=user_id,name,email,wants_link")
            guests = (guestRows as? [[String: Any]] ?? []).map {
                CloudGuest(
                    userID: $0["user_id"] as? String ?? UUID().uuidString,
                    name: $0["name"] as? String ?? "",
                    email: $0["email"] as? String ?? "",
                    wantsLink: $0["wants_link"] as? Bool ?? false
                )
            }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func downloadNewGuestPhotos(_ party: CloudParty) async throws {
        let rows = try await account.photoRows(party)
        photoCount = rows.count
        var items: [PhotoItem] = []
        var temporary: [URL] = []
        var newIDs: [String] = []
        for row in rows {
            guard let id = row["id"] as? String, let path = row["storage_path"] as? String,
                  !importedPhotoIDs.contains(id), (row["uploader_id"] as? String) != account.userID
            else {
                continue
            }
            let data = try await account.download(path)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + Self.fileExtension(of: data))
            try data.write(to: url)
            temporary.append(url)
            items.append(PhotoItem(origin: .file(url), name: "\(Self.guestPhotoName) \(importedPhotoIDs.count + items.count + 1)", group: String(localized: "Party guests"), sourceID: nil))
            newIDs.append(id)
        }
        guard !items.isEmpty else { return }
        await guest.addPartyPhotos(items)
        for url in temporary { try? FileManager.default.removeItem(at: url) }
        importedPhotoIDs.formUnion(newIDs)
        save()
        uploads?.refreshTVSoon(after: 5)
    }

    /// Puts the host's own party photos in the service, so the guests' gallery and party links have them.
    private func uploadHostPhotos(_ party: CloudParty) async throws {
        let pending = guest.partyPhotos.filter { !uploadedKeys.contains($0.key) && !Self.isFromGuest($0.name) }
        for photo in pending.prefix(10) {
            let origin: PhotoOrigin
            switch photo.source {
            case .library(let identifier): origin = .library(identifier)
            case .file(let fileName): origin = .file(GuestMode.partyURL(fileName))
            }
            guard let original = try? await PhotoLoader.data(for: origin),
                  let jpeg = await Task.detached(priority: .utility, operation: { Self.jpeg(from: original) }).value
            else {
                uploadedKeys.insert(photo.key)
                continue
            }
            let path = "\(party.id)/\(UUID().uuidString).jpg"
            _ = try await account.call("POST", "/storage/v1/object/party-photos/\(path)", data: jpeg, contentType: "image/jpeg")
            _ = try await account.call("POST", "/rest/v1/party_photos", body: ["party_id": party.id, "storage_path": path])
            uploadedKeys.insert(photo.key)
            save()
        }
    }

    nonisolated private static func fileExtension(of data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?
        else {
            return "jpg"
        }
        return UTType(type)?.preferredFilenameExtension ?? "jpg"
    }

    /// At most 3840 pixels on the long side, as JPEG, so any browser can show it.
    nonisolated private static func jpeg(from data: Data) -> Data? {
        guard let image = try? ImageLoader.image(from: data, maxPixelSize: 3840) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
