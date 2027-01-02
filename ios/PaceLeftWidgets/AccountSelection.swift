import PaceLeftKit
import AppIntents
import WidgetKit

/// One account, as offered in the widget's "Edit Widget" screen.
/// Carries only the account key and its display name; no usage values.
struct WidgetAccount: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Account"
    static let defaultQuery = WidgetAccountQuery()

    /// `Connection.key` ("<provider>:<id>").
    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

extension WidgetAccount {
    /// Lets a slot be cleared again. Never a real account key (those contain ":").
    static let none = WidgetAccount(id: "none", title: String(localized: "None"))
}

struct WidgetAccountQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetAccount] {
        let all = [WidgetAccount.none] + Self.all()
        let map = OverviewProvider.connectionMap(), known = Set(all.map(\.id))
        // Accounts removed in the app since the widget was configured simply drop out. One merged into
        // another keeps the id the widget was set up with, under the name of the account that stayed.
        return identifiers.compactMap { id in
            let current = map.resolve(id, known: known)
            return all.first { $0.id == current }.map { WidgetAccount(id: id, title: $0.title) }
        }
    }

    func suggestedEntities() async throws -> [WidgetAccount] { [.none] + Self.all() }

    static func all() -> [WidgetAccount] {
        (OverviewProvider.connectionStore()?.readIfPresent() ?? [])
            .ordered()
            .map { WidgetAccount(id: $0.key, title: $0.displayName) }
    }
}

/// Per-widget account choice in four slots, shown top to bottom. A multi-select list was not used:
/// the system edit screen gives no clear way to remove an item from it. Every slot empty or "None"
/// means "follow the app's 'show in widget' setting".
struct SelectAccountsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Accounts to Show"
    static let description = IntentDescription("Choose the accounts this widget shows. If all are None, it follows the app's Show in Widget setting.")

    @Parameter(title: "Account 1") var account1: WidgetAccount?
    @Parameter(title: "Account 2") var account2: WidgetAccount?
    @Parameter(title: "Account 3") var account3: WidgetAccount?
    @Parameter(title: "Account 4") var account4: WidgetAccount?

    init() {}

    var selectedKeys: [String] {
        [account1, account2, account3, account4].compactMap { $0?.id }.filter { $0 != WidgetAccount.none.id }
    }
}
