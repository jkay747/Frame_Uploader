import Foundation
import os

/// The user's Kay2-Do account, for showing their Kay2-dos on the morning screen. It's a separate account
/// from the PixtureFrame one: the same email sign-in the Kay2-Do app and web list use. PixtureFrame only
/// reads tasks; the server's row level security decides which ones this account can see.
@MainActor
final class Kay2DoAccount: ObservableObject {
    static let shared = Kay2DoAccount()

    /// Kay2-Do's Supabase project. The publishable key is meant to be public.
    private static let baseURL = "https://qgeyztbxylsuihpzpnlb.supabase.co"
    private static let publishableKey = "sb_publishable_vEhP3QStrD7gKUtI3uBMXw_wFZbh1M2"

    enum Problem: LocalizedError {
        case signedOut
        case notACode
        case server(Int, String)

        var errorDescription: String? {
            switch self {
            case .signedOut: return String(localized: "Sign in to Kay2-Do again.")
            case .notACode: return String(localized: "That isn't a 6-digit code or a sign-in link. Paste either one from the Kay2-Do email.")
            case .server(_, let message): return message
            }
        }
    }

    @Published private(set) var email: String?
    @Published private(set) var isBusy = false
    @Published var problem: String?

    var isSignedIn: Bool { email != nil }
    private(set) var userID: String?

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    /// A renewal in progress. The refresh token works once, so everyone who needs a session waits for the same one.
    private var renewal: Task<String, Error>?
    private var cached: (tasks: [Kay2DoTask], at: Date)?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "kay2do")
    private static let refreshAccount = "kay2doRefreshToken"
    private static let emailKey = "kay2doEmail"
    private static let userKey = "kay2doUserID"
    private static let cacheTime: TimeInterval = 5 * 60

    init() {
        if Keychain.read(Self.refreshAccount) != nil {
            email = UserDefaults.standard.string(forKey: Self.emailKey)
            userID = UserDefaults.standard.string(forKey: Self.userKey)
        }
    }

    // MARK: - Signing in

    /// Emails a sign-in link (and a code, if Kay2-Do's emails include one). Returns whether it was sent.
    func sendCode(to email: String) async -> Bool {
        await run {
            // No new accounts from here: someone without one would only see an empty list.
            _ = try await self.request("POST", "/auth/v1/otp", body: ["email": email, "create_user": false], token: nil)
        }
    }

    /// Finishes signing in with what the user pasted: the code or the link from the email.
    func signIn(email: String, pasted: String) async {
        _ = await run {
            guard let proof = Kay2DoSignIn.parse(pasted) else { throw Problem.notACode }
            let reply = try await self.request("POST", "/auth/v1/verify", body: proof.verifyBody(email: email), token: nil)
            try self.keepSession(reply)
        }
    }

    func signOut() {
        Keychain.delete(Self.refreshAccount)
        UserDefaults.standard.removeObject(forKey: Self.emailKey)
        UserDefaults.standard.removeObject(forKey: Self.userKey)
        email = nil
        userID = nil
        accessToken = nil
        accessExpiry = .distantPast
        cached = nil
    }

    // MARK: - Tasks

    /// Every open task the account can see, at most five minutes old. If Kay2-Do can't be reached, the
    /// last ones read are used for up to an hour.
    func openTasks() async throws -> [Kay2DoTask] {
        if let cached, Date().timeIntervalSince(cached.at) < Self.cacheTime { return cached.tasks }
        do {
            let token = try await validToken()
            let data = try await request("GET", "/rest/v1/tasks?done=eq.false&select=" + Kay2DoTask.columns, body: nil, token: token)
            let tasks = try JSONDecoder().decode([Kay2DoTask].self, from: data)
            // Signed out while this was loading: the answer isn't anyone's any more.
            guard isSignedIn else { throw Problem.signedOut }
            cached = (tasks, Date())
            return tasks
        } catch {
            log.error("Couldn't read Kay2-dos: \(error.localizedDescription, privacy: .public)")
            if isSignedIn, let cached, Date().timeIntervalSince(cached.at) < 60 * 60 { return cached.tasks }
            throw error
        }
    }

    // MARK: - Internals

    private func run(_ work: () async throws -> Void) async -> Bool {
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            try await work()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private func validToken() async throws -> String {
        if let accessToken, Date() < accessExpiry { return accessToken }
        if let renewal { return try await renewal.value }
        let task = Task { try await renewSession() }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private func renewSession() async throws -> String {
        guard let refresh = Keychain.read(Self.refreshAccount) else { throw Problem.signedOut }
        do {
            let reply = try await request("POST", "/auth/v1/token?grant_type=refresh_token", body: ["refresh_token": refresh], token: nil)
            // Signed out in the meantime: don't sign back in.
            guard Keychain.read(Self.refreshAccount) == refresh else { throw Problem.signedOut }
            try keepSession(reply)
        } catch Problem.server(let status, _) where (400..<500).contains(status) && status != 429 {
            // The refresh token was refused: the sign-in is over.
            signOut()
            throw Problem.signedOut
        }
        guard let accessToken else { throw Problem.signedOut }
        return accessToken
    }

    private func keepSession(_ data: Data) throws {
        struct Reply: Decodable {
            struct User: Decodable {
                var id: String
                var email: String?
            }
            var access_token: String
            var refresh_token: String
            var expires_in: Double?
            var user: User
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else {
            throw Problem.server(200, String(localized: "Kay2-Do's sign-in answer couldn't be read."))
        }
        accessToken = reply.access_token
        accessExpiry = Date().addingTimeInterval((reply.expires_in ?? 3600) - 60)
        Keychain.write(reply.refresh_token, account: Self.refreshAccount)
        userID = reply.user.id
        email = reply.user.email ?? email ?? String(localized: "Signed in")
        UserDefaults.standard.set(userID, forKey: Self.userKey)
        UserDefaults.standard.set(email, forKey: Self.emailKey)
    }

    private func request(_ method: String, _ path: String, body: [String: Any]?, token: String?) async throws -> Data {
        var request = URLRequest(url: URL(string: Self.baseURL + path)!, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue(Self.publishableKey, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = ["msg", "message", "error_description", "error"].compactMap { info?[$0] as? String }.first
            throw Problem.server(status, Self.friendly(message, status: status))
        }
        return data
    }

    private static func friendly(_ message: String?, status: Int) -> String {
        guard let message else { return String(localized: "Kay2-Do answered with error \(status).") }
        let lower = message.lowercased()
        if lower.contains("signups not allowed") {
            return String(localized: "There's no Kay2-Do account with that email. Use the one you sign in to Kay2-Do with.")
        }
        if lower.contains("expired") || lower.contains("invalid") {
            return String(localized: "That code or link has expired or was already used. Send a new email, and paste from it without opening the link.")
        }
        return message
    }
}
