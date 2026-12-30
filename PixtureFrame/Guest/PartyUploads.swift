import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import ImageIO
import os
import Photos
import UniformTypeIdentifiers

/// A guest who sent photos to the party.
struct PartyGuest: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// Empty when they didn't ask for the link.
    var email: String
    var photos: Int
    var lastUpload: Date
}

/// Guest uploads in Party mode (Pro): a QR code on the TV and in the app opens an upload page served
/// by this Mac on the home Wi-Fi. Guests' photos join the party set and show on the TV a little later.
/// Guests can leave an email address; after the party the host saves everything to an Apple Photos
/// album, shares it, and emails the guests the link from their own mail app.
///
/// Every location has its own (see `Guests`); settings and the guest list are saved in party-uploads.json.
@MainActor
final class PartyUploads: ObservableObject {
    let locationID: UUID
    private let guest: GuestMode
    private let cloud: LocationParty

    nonisolated static let defaultPartyName = String(localized: "My Pixture Party")

    @Published private(set) var enabled = false
    @Published var showQROnTV = true {
        didSet { if showQROnTV != oldValue { save(); refreshTVSoon(after: 2) } }
    }
    @Published var partyName = PartyUploads.defaultPartyName {
        didSet { if partyName != oldValue { save(); server?.partyName = displayName } }
    }
    /// The link to the shared photos that guests are emailed afterwards.
    @Published var shareLink = "" {
        didSet { if shareLink != oldValue { save() } }
    }
    @Published private(set) var guests: [PartyGuest] = []
    @Published private(set) var uploadURL: URL?
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var problem: String?
    @Published private(set) var isSavingAlbum = false
    @Published private(set) var albumNote: String?

    private var token = PartyUploads.newToken()
    private var server: PartyServer?
    private var refreshTask: Task<Void, Never>?
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "party")

    private struct Saved: Codable {
        var enabled: Bool
        var showQROnTV: Bool
        var partyName: String
        var shareLink: String
        var token: String
        var guests: [PartyGuest]
    }

    private var cardURL: URL { PartyPhoto.directory.appendingPathComponent("scan-to-add-photos-\(locationID.uuidString).png") }

    init(locationID: UUID, guest: GuestMode, cloud: LocationParty) {
        self.locationID = locationID
        self.guest = guest
        self.cloud = cloud
        guard let data = try? Data(contentsOf: LocationFiles.url(LocationFiles.partyUploads, at: locationID)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data)
        else { return }
        enabled = saved.enabled
        showQROnTV = saved.showQROnTV
        // Parties saved with the old default name get the new one.
        partyName = saved.partyName == "the party" ? Self.defaultPartyName : saved.partyName
        shareLink = saved.shareLink
        token = saved.token
        guests = saved.guests
    }

    private func save() {
        let saved = Saved(enabled: enabled, showQROnTV: showQROnTV, partyName: partyName, shareLink: shareLink, token: token, guests: guests)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        LocationFiles.write(data, LocationFiles.partyUploads, at: locationID)
    }

    /// The "Scan to add your photos" picture, if it belongs on this location's TVs now.
    func cardIfShown() -> URL? {
        guard enabled, showQROnTV, FileManager.default.fileExists(atPath: cardURL.path) else { return nil }
        return cardURL
    }

    /// The name to show for the party, never empty.
        var displayName: String {
        let trimmed = partyName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultPartyName : trimmed
    }

    var guestEmails: [String] {
        var seen: Set<String> = []
        return guests.map(\.email).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    // MARK: - On and off

    /// Turns guest uploads on or off. The page only runs while Party mode is on.
    func setEnabled(_ on: Bool) async {
        enabled = on
        save()
        await syncWithMode()
        refreshTVSoon(after: 2)
    }

    /// The Mac is at this location, or it isn't known where it is.
    var isHere: Bool {
        let store = TVStore.shared
        return store.location(store.currentLocationID) == nil || store.currentLocationID == locationID
    }

    /// Starts or stops the upload page to match the mode: it runs only in Party mode with uploads on.
    func syncWithMode() async {
        let wanted = enabled && guest.mode == .party && Premium.isUnlocked
        // With a cloud party, the QR code opens the PixtureFrame guest page instead, which works
        // from anywhere; the Mac only fetches what guests send.
        if wanted, PartyCloud.shared.isSignedIn, let link = cloud.guestLink {
            if server != nil { stopServer() }
            if uploadURL != link {
                uploadURL = link
                problem = nil
                makeQRImages()
            }
            cloud.startPolling()
            return
        }
        cloud.stopPolling()
        if server == nil, uploadURL != nil {
            uploadURL = nil
            qrImage = nil
        }
        // Guests reach the page over this Mac's own network, so it only runs while the Mac is there.
        if wanted, isHere, server == nil {
            await startServer()
        } else if !wanted || !isHere, server != nil {
            stopServer()
        }
    }

    /// This location is going away.
    func stop() {
        refreshTask?.cancel()
        stopServer()
        try? FileManager.default.removeItem(at: cardURL)
    }

    /// A new secret link: the old QR code stops working.
    func makeNewLink() async {
        token = Self.newToken()
        save()
        stopServer()
        await syncWithMode()
        refreshTVSoon(after: 2)
    }

    private func startServer() async {
        problem = nil
        let server = PartyServer(token: token) { [weak self] submission in
            await self?.receive(submission) ?? 0
        }
        server.partyName = displayName
        do {
            let port = try await server.start()
            self.server = server
            guard let address = Self.localIPv4() else {
                problem = String(localized: "This Mac isn't on a Wi-Fi or wired network, so guests can't reach it.")
                stopServer()
                return
            }
            uploadURL = URL(string: "http://\(address):\(port)/p/\(token)/")
            makeQRImages()
            log.info("Party upload page at port \(port)")
        } catch {
            problem = String(localized: "The upload page couldn't start: \(error.localizedDescription)")
            server.stop()
        }
    }

    private func stopServer() {
        server?.stop()
        server = nil
        uploadURL = nil
        qrImage = nil
    }

    private static func newToken() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<10).map { _ in letters.randomElement()! })
    }

    // MARK: - Receiving photos

    func receive(_ submission: PartyServer.Submission) async -> Int {
        guard enabled, guest.mode == .party else { return 0 }
        let who = submission.guestName.isEmpty ? String(localized: "Guest") : submission.guestName
        var items: [PhotoItem] = []
        var temporary: [URL] = []
        for (index, upload) in submission.uploads.enumerated() {
            // Only images ImageIO can read: no videos, documents or anything else.
            guard let source = CGImageSourceCreateWithData(upload.data as CFData, nil),
                  CGImageSourceGetCount(source) > 0,
                  let typeID = CGImageSourceGetType(source) as String?
            else {
                continue
            }
            let fileExtension = UTType(typeID)?.preferredFilenameExtension ?? "jpg"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + fileExtension)
            do {
                try upload.data.write(to: url)
            } catch {
                continue
            }
            temporary.append(url)
            items.append(PhotoItem(origin: .file(url), name: "\(who) \(index + 1)", group: String(localized: "Party guests"), sourceID: nil))
        }
        let failed = items.isEmpty ? 0 : await guest.addPartyPhotos(items)
        for url in temporary { try? FileManager.default.removeItem(at: url) }
        let accepted = items.count - failed
        guard accepted > 0 else { return 0 }

        let email = submission.email
        if !email.isEmpty, let index = guests.firstIndex(where: { $0.email.lowercased() == email.lowercased() }) {
            guests[index].photos += accepted
            guests[index].lastUpload = Date()
            if !submission.guestName.isEmpty { guests[index].name = submission.guestName }
        } else {
            guests.append(PartyGuest(name: who, email: email, photos: accepted, lastUpload: Date()))
        }
        save()
        // Wait for a lull so a burst of uploads goes to the TV in one refresh.
        refreshTVSoon(after: 20)
        return accepted
    }

    /// Puts the party set on the TVs after a short wait, if Party mode is on.
    func refreshTVSoon(after seconds: Double) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.guest.mode == .party else { return }
            Guests.shared.scheduler?.guestModeChanged(at: self.locationID)
        }
    }

    func clearGuests() {
        guests = []
        save()
    }

    // MARK: - QR code

    private func makeQRImages() {
        guard let uploadURL, let qr = Self.qrCode(for: uploadURL.absoluteString) else { return }
        qrImage = NSImage(cgImage: qr, size: NSSize(width: 220, height: 220))
        let isCloud = uploadURL.scheme == "https"
        if let card = Self.card(qr: qr, partyName: displayName, cloud: isCloud),
           let data = NSBitmapImageRep(cgImage: card).representation(using: .png, properties: [:]) {
            try? data.write(to: cardURL, options: .atomic)
        }
    }

    private static func qrCode(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 24, y: 24))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }

    /// A 3840 × 2160 picture for the TV: the QR code and a line of instructions.
    private static func card(qr: CGImage, partyName: String, cloud: Bool) -> CGImage? {
        let width = 3840, height = 2160
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(calibratedWhite: 0.08, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        // The code on a white square with a quiet zone, on the left.
        let side: CGFloat = 1300
        let box = NSRect(x: 320, y: (CGFloat(height) - side) / 2, width: side, height: side)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: box, xRadius: 40, yRadius: 40).fill()
        context.cgContext.interpolationQuality = .none
        context.cgContext.draw(qr, in: box.insetBy(dx: 90, dy: 90))

        let left = box.maxX + 220
        let title: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 190, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 96, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.8, alpha: 1),
        ]
        let textWidth = CGFloat(width) - left - 240
        NSAttributedString(string: String(localized: "Add your photos"), attributes: title)
            .draw(in: NSRect(x: left, y: 1180, width: textWidth, height: 260))
        NSAttributedString(
            string: cloud
                ? String(localized: "Point your phone's camera at the code to add your photos of \(partyName) to this screen, and get everyone's photos after the party.")
                : String(localized: "Point your phone's camera at the code to add your photos of \(partyName) to this screen. Join this home's Wi-Fi first."),
            attributes: body
        ).draw(in: NSRect(x: left, y: 560, width: textWidth, height: 560))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    // MARK: - After the party

    /// Saves every party photo (yours and the guests') to a new Apple Photos album. Share it from
    /// Photos as a shared album with Public Website on to get a link for the guests.
    func saveAlbumToPhotos() async {
        guard !isSavingAlbum else { return }
        isSavingAlbum = true
        defer { isSavingAlbum = false }
        guard await PhotoLibrary.requestAccess() else {
            albumNote = String(localized: "PixtureFrame needs access to Photos. Turn it on in System Settings › Privacy & Security › Photos.")
            return
        }
        let photos = guest.partyPhotos
        guard !photos.isEmpty else {
            albumNote = String(localized: "There are no party photos yet.")
            return
        }
        let title = "\(displayName.prefix(1).uppercased() + displayName.dropFirst()) (\(Date().formatted(date: .abbreviated, time: .omitted)))"
        var libraryIDs: [String] = []
        var files: [URL] = []
        for photo in photos {
            switch photo.source {
            case .library(let identifier): libraryIDs.append(identifier)
            case .file(let fileName): files.append(GuestMode.partyURL(fileName))
            }
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let album = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                var placeholders: [PHObjectPlaceholder] = []
                for url in files where FileManager.default.fileExists(atPath: url.path) {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, fileURL: url, options: nil)
                    if let placeholder = request.placeholderForCreatedAsset { placeholders.append(placeholder) }
                }
                album.addAssets(placeholders as NSArray)
                if !libraryIDs.isEmpty {
                    album.addAssets(PHAsset.fetchAssets(withLocalIdentifiers: libraryIDs, options: nil))
                }
            }
            albumNote = String(localized: "Saved \(photos.count) photos to the album “\(title)” in Photos. To share it: in Photos, select the album's photos, choose Share › Shared Albums, make a new shared album, then turn on Public Website in its settings and copy the link into the box below.")
        } catch {
            albumNote = String(localized: "Couldn't make the album: \(error.localizedDescription)")
        }
    }

    /// Opens a new email in the user's mail app to every guest who left an address (in Bcc), with the link.
    func emailGuests() -> String? {
        let emails = guestEmails
        guard !emails.isEmpty else { return String(localized: "No guest left an email address.") }
        let link = shareLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return String(localized: "Paste the link to the shared photos first.") }
        let subject = String(localized: "Photos from \(displayName)")
        let body = String(localized: "Thanks for coming! Here are everyone's photos from \(displayName):\n\n\(link)\n")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?,")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        let bcc = emails.map(encode).joined(separator: ",")
        guard let url = URL(string: "mailto:?bcc=\(bcc)&subject=\(encode(subject))&body=\(encode(body))") else {
            return String(localized: "Couldn't make the email.")
        }
        NSWorkspace.shared.open(url)
        return nil
    }

    // MARK: - Network address

    /// This Mac's IPv4 address on the local network (Wi-Fi or Ethernet).
    static func localIPv4() -> String? {
        var addresses: [(name: String, address: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  (interface.ifa_flags & UInt32(IFF_UP)) != 0, (interface.ifa_flags & UInt32(IFF_LOOPBACK)) == 0
            else {
                continue
            }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            let name = String(cString: interface.ifa_name)
            guard !text.hasPrefix("169.254."), name.hasPrefix("en") else { continue }
            addresses.append((name, text))
        }
        return addresses.sorted { $0.name < $1.name }.first?.address
    }
}
