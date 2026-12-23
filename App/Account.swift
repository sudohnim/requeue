import AppKit
import CryptoKit

/// Signs in through the relay. The browser does the sign-in, and a link brings a one-time code back.
/// The code is useless without the verifier, which never leaves this app before the last step.
enum Account {
    enum Provider: String { case apple, google }
    private struct Session: Decodable { let token, email, device: String }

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

    @MainActor static func finish(_ url: URL) async -> Identity? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let secret = verifier else { return nil }
        verifier = nil
        do {
            guard let code = items?.first(where: { $0.name == "code" })?.value else { throw URLError(.userCancelledAuthentication) }
            var request = URLRequest(url: Preferences.relay.appending(path: "sessions"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode([
                "code": code, "verifier": secret, "device": Host.current().localizedName ?? "Mac",
            ])
            let session = try JSONDecoder().decode(Session.self, from: await Relay.send(request))
            return Identity(token: session.token, device: session.device, email: session.email)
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
