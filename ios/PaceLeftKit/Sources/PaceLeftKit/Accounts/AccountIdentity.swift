import Foundation

/// Which account a Mac's values belong to, in a form that can be stored and sent: an opaque id
/// (salted hash, see `SubjectHasher`) and a masked label to tell accounts apart. Never the provider's
/// account id or a full email address.
public struct MacAccount: Codable, Hashable, Sendable {
    public static let maxLabelLength = 64
    public var id: String
    public var label: String?

    public init(id: String, label: String?) {
        self.id = id
        self.label = label
    }

    /// Lowercase hex, as `SubjectHasher` makes it: safe in record names and file keys.
    public static func isValidId(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { "0123456789abcdef".contains($0) }
    }
}

/// What a provider says about the signed-in account. In memory only: turn it into a `MacAccount`
/// before storing, sending or logging anything.
public struct AccountIdentity: Equatable, Sendable {
    /// Distinguishes account and workspace: the same person's work and personal plans differ.
    public var subject: String
    /// The first part of `subject`.
    public var provider: Provider? { subject.split(separator: "|").first.flatMap { Provider(rawValue: String($0)) } }
    public var email: String?
    public var organization: String?

    init(_ parts: [String?], email: String?, organization: String? = nil) {
        subject = parts.map { ($0 ?? "").lowercased() }.joined(separator: "|")
        self.email = email
        self.organization = organization
    }

    public func account(_ hasher: SubjectHasher) -> MacAccount {
        // Default organization names repeat the full email ("a@b.c's Organization"); those are left out.
        let org = organization.flatMap { $0.contains("@") || $0.isEmpty ? nil : $0 }
        let label = [org, email.flatMap(Self.mask)].compactMap { $0 }.joined(separator: " · ")
            .components(separatedBy: .newlines).joined(separator: " ")
        return MacAccount(id: hasher.hash(subject), label: label.isEmpty ? nil : String(label.prefix(MacAccount.maxLabelLength)))
    }

    /// "someone@example.com" → "so***@example.com"; nil when it isn't an email address.
    static func mask(_ email: String) -> String? {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return "\(parts[0].prefix(parts[0].count > 3 ? 2 : 1))***@\(parts[1])"
    }

    // MARK: Sources. nil when signed out or the account can't be told.

    /// `claude auth status --json`.
    public static func claudeAuthStatus(_ data: Data) -> AccountIdentity? {
        guard let v = try? JSONValue.parse(data), v["loggedIn"]?.bool == true else { return nil }
        guard let email = v["email"]?.string, let org = v["orgId"]?.string else { return nil }
        return AccountIdentity(["claude", email, org], email: email, organization: v["orgName"]?.string)
    }

    /// Codex App Server `account/read`.
    public static func codexAccount(_ data: Data) -> AccountIdentity? {
        guard let v = try? JSONValue.parse(data), let account = v["account"], account.object != nil else { return nil }
        let email = account["email"]?.string
        let workspace = v["workspaceRouting"]?["chatgptAccountId"]?.string
        guard let user = v["userId"]?.string ?? email else { return nil }
        return AccountIdentity(["codex", user, workspace], email: email, organization: account["workspaceName"]?.string)
    }

    /// `grok whoami --format json`.
    public static func grokWhoami(_ data: Data) -> AccountIdentity? {
        guard let v = try? JSONValue.parse(data), v["isAuthenticated"]?.bool == true, let info = v["userInfo"] else { return nil }
        let email = info["email"]?.string
        guard let user = info["userId"]?.string ?? info["userId"]?.int.map(String.init) ?? email else { return nil }
        return AccountIdentity(["grok", user], email: email)
    }
}
