import AppKit
import CryptoKit

/// Signs in through the relay. The browser does the sign-in, and a link brings a one-time code back.
/// The code is useless without the verifier, which never leaves this app before the last step.
enum Account {
    enum Provider: String { case apple, google }
    private struct Session: Decodable { let token, email: String }

    private static var verifier: String?
    private(set) static var failed = false

    static func signIn(with provider: Provider) {
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { encode(Data($0)) }
        verifier = secret
        failed = false
        let challenge = encode(Data(SHA256.hash(data: Data(secret.utf8))))
        System.open(
            Preferences.relay.appending(path: "login/\(provider.rawValue)")
                .appending(queryItems: [URLQueryItem(name: "challenge", value: challenge)]))
    }

    @MainActor static func finish(_ url: URL) async {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let secret = verifier else { return }
        verifier = nil
        do {
            guard let code = items?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
            var request = URLRequest(url: Preferences.relay.appending(path: "sessions"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode([
                "code": code, "verifier": secret, "device": Host.current().localizedName ?? "Mac",
            ])
            let session = try JSONDecoder().decode(Session.self, from: try await send(request))
            try System.saveSession(session.token)
            Preferences.account = session.email
        } catch {
            failed = true
            System.report("the sign-in failed", error)
        }
    }

    /// This Mac forgets the session at once, also when the relay does not answer.
    static func signOut() {
        guard let token = System.session() else { return Preferences.account = nil }
        do { try System.saveSession(nil) } catch { System.report("the session was not deleted", error) }
        Preferences.account = nil
        var request = URLRequest(url: Preferences.relay.appending(path: "sessions/current"))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        Task { do { _ = try await send(request) } catch { System.report("the relay did not end the session", error) } }
    }

    private static func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await System.fetch(request)
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else { throw URLError(.badServerResponse) }
        return data
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
