import AppKit
import AuthenticationServices
import CryptoKit

/// Signs in through the relay. For Google, the browser does the sign-in, and a link brings a one-time code back.
/// The code is useless without the verifier, which never leaves this app before the last step.
enum Account {
    private struct Session: Decodable { let token, email, device: String }

    private static var verifier: String?
    private(set) static var failed = false
    /// Gets the result of a sign-in with Apple. Google comes back through a link.
    static var arrived: (Identity?) -> Void = { _ in }

    static func signInWithGoogle() {
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { encode(Data($0)) }
        verifier = secret
        failed = false
        let challenge = encode(Data(SHA256.hash(data: Data(secret.utf8))))
        System.open(
            Preferences.relay.appending(path: "login/google")
                .appending(queryItems: [URLQueryItem(name: "challenge", value: challenge)]))
    }

    /// macOS asks the person. The relay accepts the token only with the nonce.
    @MainActor static func signInWithApple() async {
        let nonce = SymmetricKey(size: .bits256).withUnsafeBytes { encode(Data($0)) }
        let hash = SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
        failed = false
        do {
            let apple = try await System.appleToken(hash)
            arrived(try await start("sessions/apple", ["token": apple.token, "code": apple.code, "nonce": nonce], "apple"))
        } catch {
            failed = true
            if (error as? ASAuthorizationError)?.code != .canceled { System.report("the sign-in failed", error) }
            arrived(nil)
        }
    }

    private static func start(_ path: String, _ body: [String: String], _ provider: String) async throws -> Identity {
        var request = URLRequest(url: Preferences.relay.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body.merging(["device": Host.current().localizedName ?? "Mac"]) { $1 })
        let session = try JSONDecoder().decode(Session.self, from: await Relay.send(request))
        Analytics.send("signed in", ["provider": provider])
        return Identity(token: session.token, device: session.device, email: session.email)
    }

    @MainActor static func finish(_ url: URL) async -> Identity? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let secret = verifier else { return nil }
        verifier = nil
        do {
            guard let code = items?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
            return try await start("sessions", ["code": code, "verifier": secret], "google")
        } catch {
            failed = true
            System.report("the sign-in failed", error)
            return nil
        }
    }

    private static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
