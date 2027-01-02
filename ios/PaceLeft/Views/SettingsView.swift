import PaceLeftKit
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDeleteHistory = false

    var body: some View {
        NavigationStack {
            List {
                if model.hasConnections {
                    Section("Accounts") {
                        ForEach(model.connections) { connection in
                            NavigationLink {
                                AccountSettingsView(connectionKey: connection.key)
                            } label: {
                                AccountRow(connection: connection)
                            }
                        }
                    }
                }

                MacSection()

                Section {
                    Picker("Chart Style", selection: Bindable(model).chartStyle) {
                        Text("Ring").tag(ChartStyle.ring)
                        Text("Bar").tag(ChartStyle.bar)
                    }
                } header: {
                    Text("Display")
                } footer: {
                    Text("Applies to the app and widgets.")
                }

                Section {
                    Button("Refresh Now") { Task { await model.refresh() } }
                    Button("Clear Cache") { model.clearCache() }
                    Button("Delete Usage History", role: .destructive) { confirmDeleteHistory = true }
                    NavigationLink("Diagnostics") { DiagnosticsView() }
                } header: {
                    Text("Data")
                } footer: {
                    Text("Usage history is kept only on this device.")
                }

                Section("About") {
                    Text("Percentages are quota shares reported by the provider, not token counts.")
                    Text("While the app is open it refreshes about every 5 minutes. iOS does not guarantee background refresh.")
                    Text("PaceLeft never asks for a password or token. Your Mac reads usage from each provider's own command-line tool.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .brandList()
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete all usage history?", isPresented: $confirmDeleteHistory, titleVisibility: .visible) {
                Button("Delete History", role: .destructive) { Task { await model.deleteHistory() } }
            } message: {
                Text("This can't be undone. Your accounts stay turned on.")
            }
        }
    }

}

private struct AccountRow: View {
    let connection: Connection

    var body: some View {
        HStack(spacing: 6) {
            ProviderDot(provider: connection.provider)
            Text(connection.displayName).lineLimit(1)
            Spacer()
            if !connection.showInWidget {
                Image(systemName: "eye.slash").font(.caption).foregroundStyle(Brand.secondaryText)
                    .accessibilityLabel("Hidden from widget")
            }
        }
    }
}

/// One account: alias, widget visibility and where its values come from.
struct AccountSettingsView: View {
    let connectionKey: String
    @Environment(AppModel.self) private var model
    @State private var alias = ""
    /// As it was when the field was filled: only an edit is saved, even if the account changed meanwhile.
    @State private var loadedAlias = ""

    var body: some View {
        if let connection = model.connection(key: connectionKey) {
            content(connection)
        } else {
            ContentUnavailableView("Account turned off", systemImage: "person.crop.circle.badge.minus")
        }
    }

    private func content(_ connection: Connection) -> some View {
        Form {
            Section {
                TextField("Alias (e.g. Work, Personal)", text: $alias)
                    .textInputAutocapitalization(.never)
                    .onChange(of: alias) { _, new in
                        if new.count > Connection.maxAliasLength { alias = String(new.prefix(Connection.maxAliasLength)) }
                    }
            } header: {
                Text("Alias")
            } footer: {
                Text("A name that tells accounts of the same service apart. Leave it empty to show only the service name.")
            }
            Section {
                Toggle("Show in Widget", isOn: Binding(
                    get: { connection.showInWidget },
                    set: { model.setShowInWidget(connection, $0) }))
                    .tint(Brand.mint)
            } footer: {
                Text("Widgets show up to the first 4 accounts set to show, unless a widget picks its own accounts in Edit Widget.")
            }
            Section {
                LabeledContent("Mac", value: model.macNames(connection))
                LabeledContent("Account", value: connection.source.account?.label ?? String(localized: "Account unknown"))
                if let status = model.state(connection).flatMap({ UsagePresentation.statusText($0, now: model.now) }) {
                    LabeledContent("Status", value: status)
                }
            } footer: {
                Text("To stop showing this account, turn it off under Settings → Mac.")
            }
        }
        .brandList()
        .navigationTitle(connection.displayName)
        .onAppear {
            alias = connection.alias ?? ""
            loadedAlias = alias
        }
        .onDisappear { saveAlias() }
        .onSubmit { saveAlias() }
    }

    private func saveAlias() {
        guard alias != loadedAlias, let connection = model.connection(key: connectionKey),
              Connection.cleanAlias(alias) != connection.alias else { return }
        model.rename(connection, alias: alias)
        loadedAlias = alias
    }
}

/// What the Macs put in the user's iCloud private database. Each account is listed once with the Macs
/// that report it (one that is unknown, once per Mac) and its own switch, off until the user turns it on.
private struct MacSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if model.companionAvailable {
                if model.macItems.isEmpty {
                    if model.macFeedsRead == nil {
                        ProgressView()
                    } else if model.macFeedsRead == true {
                        Text("Nothing from a Mac yet. In PaceLeft on your Mac, turn on Send to iPhone for an account.")
                            .foregroundStyle(.secondary)
                    }
                }
                if model.macFeedsRead == false {
                    Text("Couldn't read iCloud. Check that you're signed in and online.").foregroundStyle(Brand.amber)
                }
                ForEach(model.macItems, id: \.feed.id) { item in
                    feedRow(item.feed, sending: item.sending)
                }
            } else {
                Text("This build isn't set up for iCloud.").foregroundStyle(.secondary)
            }
            MacAppLink()
        } header: {
            Text("Mac")
        } footer: {
            Text("Shows the usage that PaceLeft on your Mac reads from Claude Code, Codex and Grok. Turn on the accounts you want on this iPhone. Only usage percentages, reset times, plan names, the Mac's name and a masked account name travel, through your own iCloud. No sign-in data leaves your Mac.")
        }
        .task { await model.discoverMacs() }
    }

    private func feedRow(_ feed: MacFeed, sending: Bool) -> some View {
        Toggle(isOn: Binding(get: { model.connection(of: feed) != nil }, set: { on in Task { await model.setReceive(feed, on) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text([feed.provider.product, feed.plan].compactMap { $0 }.joined(separator: " · "))
                Text(feed.source.account?.label ?? String(localized: "Account unknown"))
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(feed.macs) { mac in
                    Text(sending ? "\(mac.deviceName) · \(UsagePresentation.ageText(mac.observedAt, now: model.now))"
                                 : "\(mac.deviceName) · \(String(localized: "Not being sent"))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .tint(Brand.mint)
    }
}
