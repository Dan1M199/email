import Foundation
import Observation

/// Who's signed in to the backend, and where the backend is.
/// Sign in with Apple → the backend verifies Apple's identity token and returns an app JWT (SPEC A2).
@Observable
final class AppSession {
    private static let tokenKey = "appToken"
    private static let serverKey = "serverURL"
    /// The build's `PM_SERVER_URL` (Info.plist `PMServerURL`): localhost in the simulator, the ngrok domain
    /// on a phone (backend/README). A server typed in Developer → Server still wins.
    static let defaultServer = (Bundle.main.object(forInfoDictionaryKey: "PMServerURL") as? String)
        .flatMap(serverURL(from:)) ?? URL(string: "http://localhost:8000")!

    private(set) var token: String?
    private(set) var serverURL: URL

    var isSignedIn: Bool { token != nil }

    init() {
        serverURL = UserDefaults.standard.url(forKey: Self.serverKey) ?? Self.defaultServer
        token = Keychain.read(Self.tokenKey)
        if token == nil, let previous = Keychain.read(Self.tokenKey, legacy: true),
           Keychain.write(previous, for: Self.tokenKey) {
            token = previous
            Keychain.removeLegacyToken()
        }
    }

    var api: APIClient {
        APIClient(baseURL: serverURL, token: token) { [weak self] in
            Task { @MainActor in self?.signOut() }
        }
    }

    /// A typed server address, if it's a usable http(s) URL with a host ("https://x.trycloudflare.com").
    nonisolated static func serverURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https", url.host() != nil else { return nil }
        return url
    }

    /// Changing servers signs out: the cache belongs to the old one.
    func setServer(_ url: URL) {
        guard url != serverURL else { return }
        signOut()
        serverURL = url
        UserDefaults.standard.set(url, forKey: Self.serverKey)
    }

    func signInWithApple(identityToken: String) async throws {
        struct Body: Encodable { let identityToken: String }
        let result: TokenDTO = try await api.post("/v1/auth/apple", body: Body(identityToken: identityToken))
        store(result.token)
    }

    /// Development only: the backend accepts this while APP_ENV=dev (backend/.env DEV_LOGIN_CODE).
    func signInForDevelopment(code: String) async throws {
        struct Body: Encodable { let code: String }
        let result: TokenDTO = try await api.post("/v1/auth/dev", body: Body(code: code))
        store(result.token)
    }

    func signOut() {
        if token != nil { PushNotifications.shared.signedOut(api: api) }
        Keychain.delete(Self.tokenKey)
        Keychain.removeLegacyToken()
        token = nil
    }

    private func store(_ token: String) {
        Keychain.write(token, for: Self.tokenKey)
        self.token = token
    }
}
