import CryptoKit
import Foundation

public struct SealError: Error, CustomStringConvertible {
    public let description: String
}

/// The key of an account. It seals each item, and the relay never gets it.
public struct AccountKey: Equatable, Sendable {
    public let data: Data

    public init() { data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    public init(_ data: Data) throws {
        guard data.count == 32 else { throw SealError(description: "The account key has a wrong length") }
        self.data = data
    }

    private func derive(_ use: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: data), info: Data(use.utf8), outputByteCount: 32)
    }

    /// The name of an object on the relay. The same content gets the same name on each Mac of the account.
    public func name(_ kind: String, _ key: String) -> String {
        var b = Array(HMAC<SHA256>.authenticationCode(for: Data("\(kind):\(key)".utf8), using: derive("requeue names 1")).prefix(16))
        b[6] = b[6] & 0x0f | 0x80
        b[8] = b[8] & 0x3f | 0x80
        return NSUUID(uuidBytes: b).uuidString.lowercased()
    }

    public func seal(_ content: Data, as name: String) throws -> Data {
        try AES.GCM.seal(content, using: derive("requeue content 1"), authenticating: Data(name.utf8)).combined!
    }

    public func open(_ sealed: Data, as name: String) throws -> Data {
        try AES.GCM.open(.init(combined: sealed), using: derive("requeue content 1"), authenticating: Data(name.utf8))
    }
}

/// Opens the account key when no approved Mac is left. It has 120 random bits, so no slow hash is necessary.
public struct RecoveryKey: Equatable, Sendable {
    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private let letters: String

    public init() {
        var random = SystemRandomNumberGenerator()
        letters = String((0..<24).map { _ in Self.letters.randomElement(using: &random)! })
    }

    /// Accepts spaces, dashes and small letters, and the letters that look like a digit.
    public init?(_ text: String) {
        let clean = text.uppercased().filter { $0.isLetter || $0.isNumber }
            .map { $0 == "O" ? "0" : $0 == "I" || $0 == "L" ? "1" : $0 }
        guard clean.count == 24, clean.allSatisfy(Self.letters.contains) else { return nil }
        letters = String(clean)
    }

    public var groups: [String] {
        stride(from: 0, to: 24, by: 4).map { String(letters.dropFirst($0).prefix(4)) }
    }

    private func derive(_ use: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(letters.utf8)), info: Data(use.utf8), outputByteCount: 32)
    }

    /// Shows the relay that this Mac has the recovery key.
    public var proof: String { derive("requeue recovery proof 1").withUnsafeBytes { Data($0).base64EncodedString() } }

    public func seal(_ key: AccountKey) throws -> String {
        try AES.GCM.seal(key.data, using: derive("requeue recovery 1")).combined!.base64EncodedString()
    }

    public func open(_ sealed: String) throws -> AccountKey {
        try AccountKey(AES.GCM.open(.init(combined: Data(base64Encoded: sealed) ?? Data()), using: derive("requeue recovery 1")))
    }
}

/// How an approved Mac gives the account key to a new Mac through a relay that neither trusts.
///
/// The approved Mac sends a commitment to its secret, the new Mac answers with a nonce, and then the
/// approved Mac shows the secret. Both make the same six digits from all of it. A relay that swaps a
/// key gets one guess in a million, because it must choose before it can know the digits.
public enum Pairing {
    private static let suite = HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256

    private struct Package: Codable { let encapsulated, sealed, signature: Data }

    /// What both Macs know at the end.
    public struct Session: Sendable {
        let publicKey, nonce, reveal: Data

        private var hash: Data { digest("requeue pairing 1", publicKey, nonce, reveal) }
        public var code: String {
            let number = digest("requeue code 1", hash).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return String(format: "%06d", number % 1_000_000)
        }
        var info: Data { digest("requeue key 1", hash) }
    }

    fileprivate static func digest(_ parts: Any...) -> Data {
        var hash = SHA256()
        for part in parts {
            let data = part as? Data ?? Data((part as! String).utf8)
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: data)
        }
        return Data(hash.finalize())
    }

    static func random() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }

    /// The approved Mac.
    public struct Approver: Sendable {
        private let signer = Curve25519.Signing.PrivateKey()
        private let secret = Pairing.random()
        public init() {}

        public var reveal: Data { signer.publicKey.rawRepresentation + secret }
        public var commitment: Data { digest("requeue commitment 1", reveal) }
        public func session(publicKey: Data, nonce: Data) -> Session {
            Session(publicKey: publicKey, nonce: nonce, reveal: reveal)
        }

        public func seal(_ key: AccountKey, for session: Session) throws -> String {
            let recipient = try XWingMLKEM768X25519.PublicKey(rawRepresentation: session.publicKey)
            var sender = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: session.info)
            let sealed = try sender.seal(key.data)
            let signature = try signer.signature(for: digest(session.info, sender.encapsulatedKey, sealed))
            return try JSONEncoder().encode(
                Package(encapsulated: sender.encapsulatedKey, sealed: sealed, signature: signature)
            ).base64EncodedString()
        }
    }

    /// The new Mac.
    public struct Joiner: Sendable {
        private let key: XWingMLKEM768X25519.PrivateKey
        public init() throws { key = try .generate() }

        public var publicKey: Data { key.publicKey.rawRepresentation }

        /// Nil when the secret does not match the commitment.
        public func session(commitment: Data, nonce: Data, reveal: Data) -> Session? {
            guard reveal.count == 64, digest("requeue commitment 1", reveal) == commitment else { return nil }
            return Session(publicKey: publicKey, nonce: nonce, reveal: reveal)
        }

        public func open(_ package: String, in session: Session) throws -> AccountKey {
            let package = try JSONDecoder().decode(Package.self, from: Data(base64Encoded: package) ?? Data())
            let signer = try Curve25519.Signing.PublicKey(rawRepresentation: session.reveal.prefix(32))
            guard signer.isValidSignature(package.signature, for: digest(session.info, package.encapsulated, package.sealed))
            else { throw SealError(description: "Another Mac sealed this key") }
            var recipient = try HPKE.Recipient(
                privateKey: key, ciphersuite: suite, info: session.info, encapsulatedKey: package.encapsulated)
            return try AccountKey(recipient.open(package.sealed))
        }
    }

    public static func nonce() -> Data { random() }
}
