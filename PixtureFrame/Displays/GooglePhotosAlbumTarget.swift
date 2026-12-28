import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// Signs in to Google for the Photos Library API, with PKCE and no client secret.
///
/// Since March 31, 2025 the Library API only lets an app add to and manage albums and photos it
/// created itself, which is exactly what this needs: one album per display, which Aura frames
/// (Auto-Add), Google TV ambient mode and Nest Hubs can then follow.
///
/// It needs an OAuth client ID of type "iOS" (Google uses that type for Mac apps too) from a Google
/// Cloud project with the Photos Library API turned on. The user pastes it in the Frames window.
@MainActor
final class GoogleAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = GoogleAuth()

    static let clientIDKey = "googleOAuthClientID"
    static let scopes = [
        "https://www.googleapis.com/auth/photoslibrary.appendonly",
        "https://www.googleapis.com/auth/photoslibrary.readonly.appcreateddata",
        "https://www.googleapis.com/auth/photoslibrary.edit.appcreateddata",
    ]

    @Published private(set) var isSignedIn = false
    @Published private(set) var isSigningIn = false

    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var session: ASWebAuthenticationSession?

    override init() {
        super.init()
        isSignedIn = Keychain.read(Self.refreshTokenAccount) != nil
    }

    private static let refreshTokenAccount = "google-refresh-token"

    var clientID: String {
        (UserDefaults.standard.string(forKey: Self.clientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `com.googleusercontent.apps.<id>`: Google's redirect scheme for an iOS-type client.
    private var redirectScheme: String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { return nil }
        return "com.googleusercontent.apps." + clientID.dropLast(suffix.count)
    }

    func signIn() async throws {
        guard let scheme = redirectScheme else {
            throw DisplayError.notSetUp(String(localized: "Paste a Google OAuth client ID (ending in .apps.googleusercontent.com) first."))
        }
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let redirect = "\(scheme):/oauth2redirect"
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        isSigningIn = true
        defer { isSigningIn = false }

        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: components.url!, callbackURLScheme: scheme) { url, error in
                if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: error ?? DisplayError.cancelled)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            session.start()
        }
        session = nil

        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "code" })?.value
        else {
            throw DisplayError.badResponse(String(localized: "Google's sign-in page"))
        }
        let tokens = try await tokenRequest([
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirect,
        ])
        guard let refresh = tokens["refresh_token"] as? String else {
            throw DisplayError.badResponse(String(localized: "Google (no refresh token)"))
        }
        Keychain.write(refresh, account: Self.refreshTokenAccount)
        store(tokens)
        isSignedIn = true
    }

    func signOut() {
        Keychain.delete(Self.refreshTokenAccount)
        accessToken = nil
        accessTokenExpiry = .distantPast
        isSignedIn = false
    }

    /// A current access token, refreshed when it's within a minute of expiring.
    func validAccessToken() async throws -> String {
        if let accessToken, accessTokenExpiry.timeIntervalSinceNow > 60 { return accessToken }
        guard let refresh = Keychain.read(Self.refreshTokenAccount), !clientID.isEmpty else {
            throw DisplayError.signInNeeded
        }
        let tokens: [String: Any]
        do {
            tokens = try await tokenRequest([
                "client_id": clientID,
                "refresh_token": refresh,
                "grant_type": "refresh_token",
            ])
        } catch DisplayError.http(400, _) {
            // The refresh token was revoked or expired.
            signOut()
            throw DisplayError.signInNeeded
        }
        store(tokens)
        guard let accessToken else { throw DisplayError.badResponse(String(localized: "Google (no access token)")) }
        return accessToken
    }

    private func store(_ tokens: [String: Any]) {
        accessToken = tokens["access_token"] as? String
        let lifetime = (tokens["expires_in"] as? NSNumber)?.doubleValue ?? 3000
        accessTokenExpiry = Date().addingTimeInterval(lifetime)
    }

    private func tokenRequest(_ fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = form.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw DisplayError.http(status, String(localized: "Google sign-in")) }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DisplayError.badResponse(String(localized: "Google sign-in"))
        }
        return json
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
        }
    }

    private static func randomURLSafe(_ length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return Data(bytes).base64URLEncoded
    }
}

private extension Data {
    var base64URLEncoded: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A Google Photos album that this app creates and fills. Frames that follow the album pick the
/// photos up by themselves: Aura (turn on Auto-Add for the album in the Aura app), Google TV
/// ambient mode, Nest Hub.
final class GooglePhotosAlbumTarget: DisplayTarget {
    let id: UUID
    let kind = DisplayKind.googlePhotosAlbum
    let name: String
    let capabilities: DisplayCapabilities = [.list, .delete]
    let renderSpec: RenderSpec
    private var albumID: String?
    private weak var store: DisplayStore?
    private let api = URL(string: "https://photoslibrary.googleapis.com/v1/")!

    init(display: SavedDisplay, store: DisplayStore) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        albumID = display.albumID
        self.store = store
    }

    /// Makes sure the album exists, creating it the first time (named after the display).
    func prepare() async throws {
        _ = try await GoogleAuth.shared.validAccessToken()
        if albumID != nil { return }
        let reply = try await call("albums", body: ["album": ["title": name]])
        guard let id = reply["id"] as? String else { throw DisplayError.badResponse(String(localized: "Google Photos (album)")) }
        albumID = id
        let link = reply["productUrl"] as? String
        let displayID = self.id
        await MainActor.run {
            store?.modify(displayID) {
                $0.albumID = id
                $0.albumURL = link
            }
        }
    }

    func send(_ image: RenderedImage, name: String) async throws -> String {
        try await sendBatch([(image, name)])[0]
    }

    func sendBatch(_ images: [(image: RenderedImage, name: String)]) async throws -> [String] {
        guard let albumID else { throw DisplayError.notSetUp(String(localized: "The Google Photos album isn't set up.")) }
        var ids: [String] = []
        // batchCreate takes up to 50 items at a time.
        for start in stride(from: 0, to: images.count, by: 50) {
            let chunk = Array(images[start..<min(start + 50, images.count)])
            var newItems: [[String: Any]] = []
            for (index, entry) in chunk.enumerated() {
                try Task.checkCancellation()
                let token = try await uploadBytes(entry.image.payload)
                newItems.append([
                    "simpleMediaItem": [
                        "uploadToken": token,
                        "fileName": DisplayFileName.make(entry.name, index: start + index + 1, ext: "jpg"),
                    ],
                ])
            }
            let reply = try await call("mediaItems:batchCreate", body: ["albumId": albumID, "newMediaItems": newItems])
            let results = reply["newMediaItemResults"] as? [[String: Any]] ?? []
            guard results.count == chunk.count else { throw DisplayError.badResponse(String(localized: "Google Photos (upload results)")) }
            for result in results {
                guard let item = result["mediaItem"] as? [String: Any], let id = item["id"] as? String else {
                    let message = (result["status"] as? [String: Any])?["message"] as? String ?? String(localized: "unknown reason")
                    throw DisplayError.unreachable(String(localized: "Google Photos didn't take a photo: \(message)"))
                }
                ids.append(id)
            }
        }
        return ids
    }

    /// Takes photos out of the album. They stay in the user's Google Photos library.
    func remove(_ ids: [String]) async throws {
        guard let albumID, !ids.isEmpty else { return }
        for start in stride(from: 0, to: ids.count, by: 50) {
            let chunk = Array(ids[start..<min(start + 50, ids.count)])
            _ = try await call("albums/\(albumID):batchRemoveMediaItems", body: ["mediaItemIds": chunk])
        }
    }

    func list() async throws -> [RemoteItem] {
        guard let albumID else { return [] }
        var items: [RemoteItem] = []
        var pageToken: String?
        repeat {
            var body: [String: Any] = ["albumId": albumID, "pageSize": 100]
            if let pageToken { body["pageToken"] = pageToken }
            let reply = try await call("mediaItems:search", body: body)
            for item in reply["mediaItems"] as? [[String: Any]] ?? [] {
                if let id = item["id"] as? String {
                    items.append(RemoteItem(id: id, name: item["filename"] as? String ?? id))
                }
            }
            pageToken = reply["nextPageToken"] as? String
        } while pageToken != nil
        return items
    }

    private func uploadBytes(_ data: Data) async throws -> String {
        let token = try await GoogleAuth.shared.validAccessToken()
        var request = URLRequest(url: api.appendingPathComponent("uploads"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("image/jpeg", forHTTPHeaderField: "X-Goog-Upload-Content-Type")
        request.setValue("raw", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        let (reply, response) = try await URLSession.shared.upload(for: request, from: data)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let uploadToken = String(data: reply, encoding: .utf8), !uploadToken.isEmpty else {
            throw DisplayError.http(status, String(localized: "Google Photos upload"))
        }
        return uploadToken
    }

    private func call(_ path: String, body: [String: Any]) async throws -> [String: Any] {
        let token = try await GoogleAuth.shared.validAccessToken()
        var request = URLRequest(url: URL(string: api.absoluteString + path)!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            throw DisplayError.unreachable(message.map { String(localized: "Google Photos refused the request (error \(status): \($0)).") } ?? String(localized: "Google Photos refused the request (error \(status))."))
        }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// The refresh token, kept in the login keychain.
enum Keychain {
    private static let service = "com.kay2ventures.FrameUploader"

    static func read(_ account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        delete(account)
        let item: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecValueData: Data(value.utf8),
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(_ account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
