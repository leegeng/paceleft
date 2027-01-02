import PaceLeftKit
import SwiftUI

/// How often refreshes and background runs really happened, and which Macs feed each account. The log
/// and the copied text hold no account or Mac names and no usage values.
struct DiagnosticsView: View {
    @Environment(AppModel.self) private var model
    @State private var hours = 48
    @State private var summary: DiagnosticsSummary?
    @State private var copied = false
    @State private var confirmClear = false

    var body: some View {
        List {
            Section {
                Picker("Period", selection: $hours) {
                    Text("24 hours").tag(24)
                    Text("48 hours").tag(48)
                    Text("7 days").tag(168)
                }
                .pickerStyle(.segmented)
            }

            if let summary {
                Section("Background Refresh") {
                    LabeledContent("Runs", value: String(localized: "\(summary.backgroundRuns) times"))
                    LabeledContent("Last Run", value: summary.lastBackgroundRun.map { UsagePresentation.ageText($0, now: summary.now) } ?? String(localized: "None"))
                    if let gap = summary.longestBackgroundGap {
                        LabeledContent("Longest Gap", value: UsagePresentation.durationText(gap))
                    }
                    if summary.backgroundExpired > 0 {
                        LabeledContent("Stopped by Timeout", value: String(localized: "\(summary.backgroundExpired) times"))
                    }
                }

                Section {
                    LabeledContent("Timeline Runs", value: String(localized: "\(summary.widgetTimelineRuns) times"))
                    LabeledContent("Last Run", value: summary.lastWidgetTimelineRun.map { UsagePresentation.ageText($0, now: summary.now) } ?? String(localized: "None"))
                    if let gap = summary.longestWidgetTimelineGap {
                        LabeledContent("Longest Gap", value: UsagePresentation.durationText(gap))
                    }
                    row("iCloud Read Succeeded", summary.widgetReads[.succeeded] ?? 0)
                    row("iCloud Read Timed Out", summary.widgetReads[.timedOut] ?? 0, warn: true)
                    row("iCloud Read Failed", summary.widgetReads[.failed] ?? 0, warn: true)
                    row("iCloud Read Skipped", summary.widgetReads[.skipped] ?? 0)
                } header: {
                    Text("Widget Timeline")
                } footer: {
                    Text("Times iOS updated the widget on its own or after a refresh. Every widget you add counts separately. A read is skipped when no account is turned on or iCloud isn't set up.")
                }

                Section {
                    if let accounts = summary.accounts {
                        ForEach(Array(accounts.enumerated()), id: \.offset) { _, account in contribution(account, summary) }
                        if accounts.isEmpty { Text("No account is turned on.").foregroundStyle(.secondary) }
                    } else {
                        Text("iCloud hasn't been read yet.").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Macs by Account")
                } footer: {
                    Text("When each Mac last reported an account, as of the last iCloud read. The newest report is shown.")
                }

                ForEach(Provider.allCases, id: \.self) { p in
                    if let c = summary.providers[p] {
                        Section(p.displayName) {
                            LabeledContent("iCloud Reads", value: String(localized: "\(c.attempts) (\(c.ok) succeeded)"))
                            row("Old Value from Mac", c.old, warn: p != .claude) // Claude's is old whenever it isn't in use
                            row("iCloud Unavailable", c.network)
                            row("Mac Stopped Sending", c.stopped)
                            row("Other Errors", c.otherErrors, warn: true)
                            row("Widget Refresh Button", c.byTrigger[.widget] ?? 0)
                            if let ok = c.lastOk {
                                LabeledContent("Last iCloud Read", value: UsagePresentation.ageText(ok, now: summary.now))
                            }
                        }
                    }
                }

                Section {
                    Button(copied ? String(localized: "Copied") : String(localized: "Copy Summary Text")) {
                        UIPasteboard.general.string = summary.report()
                        copied = true
                    }
                    Button("Clear Diagnostics", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("A record of refresh results kept only on this device. The copied text contains no account names, Mac names or usage values; Macs appear as Mac 1, Mac 2. iOS decides when and how often background runs happen.")
                }
            } else {
                ProgressView()
            }
        }
        .brandList()
        .navigationTitle("Diagnostics")
        .task(id: hours) { await load() }
        .onChange(of: model.macFeeds) { Task { await load() } }
        .refreshable { await load() }
        .confirmationDialog("Clear diagnostics?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                Task { await model.clearDiagnostics(); await load() }
            }
        }
    }

    private func contribution(_ account: AccountContribution, _ summary: DiagnosticsSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(account.name)
            if account.macs.isEmpty {
                Text("No Mac is sending").font(.subheadline).foregroundStyle(Brand.amber)
            }
            ForEach(account.macs) { mac in
                LabeledContent {
                    Text(UsagePresentation.ageText(mac.observedAt, now: summary.now))
                } label: {
                    Text(verbatim: "\(mac.deviceName) (\(summary.macLabel(mac)))")
                }
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ count: Int, warn: Bool = false) -> some View {
        LabeledContent(title) {
            Text("\(count) times").foregroundStyle(warn && count > 0 ? Brand.amber : Brand.secondaryText)
        }
    }

    private func load() async {
        copied = false
        summary = await model.diagnosticsSummary(window: TimeInterval(hours) * 3600)
    }
}
