import CryptoKit
import Foundation

/// Salted HMAC of what a provider says about an account. Each Mac makes its own random salt, so the
/// result can't be turned back into the account or matched with another Mac's.
public struct SubjectHasher: Sendable {
    private let key: SymmetricKey

    public init(salt: Data) { key = SymmetricKey(data: salt) }

    public func hash(_ subject: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data(subject.utf8), using: key)
        return mac.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
