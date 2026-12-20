import PaceLeftKit
import AppKit
import CollectorCore
import SwiftUI

/// The menu bar panel. Scrolls when several accounts make it taller than the screen.
struct PanelView: View {
    @Environment(MenuBarModel.self) private var model
    @State private var contentHeight: CGFloat = 600

    var body: some View {
        ScrollView {
            PanelContent()
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { contentHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, height in contentHeight = height }
                })
        }
        .scrollBounceBehavior(.basedOnSize)
        // An exact height: the menu bar window shrinks a scroll view that is free to shrink to nothing.
        .frame(width: 340, height: min(contentHeight, (NSScreen.main?.visibleFrame.height ?? 800) - 20))
        .onAppear { model.reload() }
    }
}

/// One card per account the Mac can observe, then the status line and app controls.
struct PanelContent: View {
    @Environment(MenuBarModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var loginError: String?

    private func sourceText(_ item: MenuBarModel.Item) -> String {
        switch item.provider {
        case .codex: T("Read from the Codex App Server every 5 minutes.", "Codex App Server에서 5분마다 읽습니다.")
        case .grok: T("Read with the Grok CLI every 10 minutes.", "Grok CLI로 10분마다 읽습니다.")
        case .claude: T("From Claude Code's status line while you use it.", "Claude Code를 쓰는 동안 상태 표시줄로 들어옵니다.")
        }
    }

    /// For an old Claude value: what brings a new one.
    private func updateHint(_ item: MenuBarModel.Item) -> String? {
        // Codex and Grok are read here; their failures are shown under the cards.
        guard item.provider == .claude,
              let hint = UsagePresentation.updateHint(item.snapshot, now: model.now) else { return nil }
        if case .installed = model.statusLine { return hint }
        return T("Install the status line hookup below to update this.", "아래에서 상태 표시줄 연결을 설치하면 갱신됩니다.")
    }

    /// A provider's accounts, or one empty card saying how to get values.
    @ViewBuilder private func cards(_ provider: Provider, empty: String) -> some View {
        let items = model.items.filter { $0.provider == provider }
        let newest = items.max { $0.snapshot.fetchedAt < $1.snapshot.fetchedAt }
        ForEach(items) { item in
            ProviderCard(provider: provider, snapshot: item.snapshot, account: item.account?.label, now: model.now,
                         source: sourceText(item), hint: updateHint(item), empty: empty) {
                HStack(spacing: 8) {
                    // An account not read for a day is probably signed out here.
                    if model.now.timeIntervalSince(item.snapshot.fetchedAt) > 86_400 {
                        Button { model.forget(item) } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.borderless)
                            .help(T("Remove from the list (history is kept)", "목록에서 빼기(기록은 남음)"))
                    }
                    if item.id == newest?.id { refreshButton(provider) }
                }
            } bottom: {
                if model.cloud != nil {
                    Toggle(T("Send to iPhone", "iPhone으로 보내기"), isOn: Binding(
                        get: { model.isSent(item) }, set: { model.setSent(item, $0) }))
                        .toggleStyle(.switch).controlSize(.mini).font(.caption)
                }
            }
        }
        if items.isEmpty {
            ProviderCard(provider: provider, snapshot: nil, account: nil, now: model.now, source: "", empty: empty) {
                refreshButton(provider)
            } bottom: {}
        }
    }

    @ViewBuilder private func refreshButton(_ provider: Provider) -> some View {
        switch provider {
        case .codex: RefreshButton(busy: model.codex == .reading) { await model.readCodex() }
        case .grok: RefreshButton(busy: model.grok == .running) { await model.readGrok() }
        case .claude: EmptyView() // its values arrive on their own
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                BrandMark(size: 18)
                Text("PaceLeft").font(.headline)
                Spacer()
                Text(T("Observed on this Mac", "이 Mac에서 관측")).font(.caption).foregroundStyle(.secondary)
            }

            cards(.claude, empty: claudeEmptyText)
            cards(.codex, empty: codexEmptyText)
            if case .failed(let message) = model.codex {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(Brand.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Hidden on Macs without the Grok CLI.
            if model.grok != .notFound || model.items.contains(where: { $0.provider == .grok }) {
                cards(.grok, empty: T("No usage yet.", "아직 사용량이 없습니다."))
                if case .failed(let message) = model.grok {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Brand.amber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("Claude Code status line", "Claude Code 상태 표시줄")).font(.subheadline)
                    Text(statusLineText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(T("Manage…", "관리…")) {
                    openWindow(id: StatusLineWindow.id)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            if model.statusLineReplaced {
                VStack(alignment: .leading, spacing: 6) {
                    Label(T("Something else replaced PaceLeft's status line, so Claude Code no longer sends usage here.",
                            "다른 도구가 PaceLeft의 상태 표시줄을 바꿔서, Claude Code가 더 이상 사용량을 보내지 않습니다."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(Brand.amber)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(T("Install Again…", "다시 설치…")) {
                            openWindow(id: StatusLineWindow.id)
                            NSApp.activate(ignoringOtherApps: true)
                        }
                        Button(T("Keep It", "그대로 두기")) { model.keepReplacedStatusLine() }
                    }
                    .controlSize(.small)
                }
            }

            ICloudRow()

            Toggle(T("Open at login", "로그인 시 열기"), isOn: Binding(
                get: { model.launchAtLogin },
                set: { loginError = model.setLaunchAtLogin($0) }))
                .toggleStyle(.switch).controlSize(.small)
                .disabled(!model.isBundled)
            if let loginError {
                Text(loginError).font(.caption).foregroundStyle(Brand.amber)
            }

            HStack {
                Button(T("Open Data Folder", "데이터 폴더 열기")) {
                    try? model.store.ensureDirectoryPublic()
                    NSWorkspace.shared.open(model.store.directory)
                }
                .buttonStyle(.borderless)
                Spacer()
                Button(T("Quit PaceLeft", "PaceLeft 종료")) { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
            }
            .font(.caption)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var claudeEmptyText: String {
        switch model.statusLine {
        case .installed:
            T("No usage yet. It arrives after Claude Code's next reply in a terminal session.",
              "아직 사용량이 없습니다. 터미널의 Claude Code가 다음에 응답하면 들어옵니다.")
        default:
            T("Install the status line hookup to see Claude usage.",
              "Claude 사용량을 보려면 상태 표시줄 연결을 설치하세요.")
        }
    }

    private var codexEmptyText: String {
        model.codex == .notFound
            ? T("Codex CLI not found. Install it and sign in with `codex login`.",
                "Codex CLI를 찾지 못했습니다. 설치한 뒤 `codex login`으로 로그인하세요.")
            : T("No usage yet.", "아직 사용량이 없습니다.")
    }

    private var statusLineText: String {
        switch model.statusLine {
        case .installed(let executable, _):
            if let bundled = model.bundledCollector, bundled != executable {
                return T("Installed · uses a collector outside this app", "설치됨 · 이 앱 밖의 수집기를 사용 중")
            }
            return T("Installed", "설치됨")
        case .notInstalled:
            return model.statusLineReplaced ? T("Replaced by another status line", "다른 상태 표시줄로 바뀜")
                                            : T("Not installed", "설치 안 됨")
        case .unreadable: return T("Settings file can't be read", "설정 파일을 읽을 수 없음")
        }
    }
}

private struct RefreshButton: View {
    let busy: Bool
    let action: () async -> Void

    var body: some View {
        Button { Task { await action() } } label: {
            if busy { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
        }
        .buttonStyle(.borderless)
        .disabled(busy)
        .help(T("Read usage now", "사용량 지금 읽기"))
    }
}

/// One account: up to two gauges (short and long window), reset times and observation age.
struct ProviderCard<Accessory: View, Bottom: View>: View {
    let provider: Provider
    let snapshot: UsageSnapshot?
    /// Masked account label, when the account is known.
    let account: String?
    let now: Date
    let source: String
    var hint: String? = nil
    let empty: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var bottom: () -> Bottom

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProviderDot(provider: provider)
                Text(provider.displayName).font(.subheadline.weight(.semibold))
                if let plan = snapshot?.plan, !plan.isEmpty {
                    Text(plan.capitalized).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                accessory()
            }
            if let account {
                Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let snapshot {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(windows(snapshot), id: \.id) { WindowGauge(window: $0, now: now) }
                    Spacer(minLength: 0)
                }
                footer(snapshot)
                bottom()
            } else {
                Text(empty).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Brand.surface.opacity(0.6)))
    }

    @ViewBuilder private func footer(_ snapshot: UsageSnapshot) -> some View {
        let passed = windows(snapshot).contains { ($0.resetsAt.map { $0 <= now }) ?? false }
        VStack(alignment: .leading, spacing: 2) {
            Text(T("Observed \(UsagePresentation.ageText(snapshot.fetchedAt, now: now))",
                   "관측 \(UsagePresentation.ageText(snapshot.fetchedAt, now: now))"))
            if passed {
                Label(T("A reset time has passed — waiting for a new observation",
                        "리셋 시각이 지났습니다 — 새 관측을 기다리는 중"), systemImage: "clock")
                    .foregroundStyle(Brand.amber)
            }
            if let hint {
                Label(hint, systemImage: "terminal").foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(source).foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func windows(_ snapshot: UsageSnapshot) -> [UsageWindow] {
        let primary = snapshot.windows.filter { $0.isPrimary && !$0.isDetail }
        let short = primary.first { $0.kind == .shortTerm }
        let long = primary.first { $0.kind != .shortTerm }
        return [short, long].compactMap { $0 }
    }
}

/// Remaining share as a ring, with the even-pace tick, the window name and the reset time.
private struct WindowGauge: View {
    let window: UsageWindow
    let now: Date

    var body: some View {
        let pace = PaceCalculator.pace(window, now: now)
        VStack(spacing: 3) {
            GaugeRing(fraction: UsagePresentation.remainingFraction(window),
                      color: UsagePresentation.barSeverity(window, now: now).brandColor,
                      baseline: pace.map { $0.expectedRemainingPercent / 100 }) {
                VStack(spacing: 0) {
                    Text(UsagePresentation.remainingText(window))
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    Text(T("left", "남음")).font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 64)
            Text(UsagePresentation.kindLabel(window)).font(.caption.weight(.medium))
            if let reset = UsagePresentation.resetText(window.resetsAt, now: now) {
                Text(reset).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 90)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(UsagePresentation.kindLabel(window)) \(UsagePresentation.remainingText(window)) \(T("left", "남음"))"))
    }
}

/// iCloud status and removing everything this Mac put there. Each card has its own switch.
private struct ICloudRow: View {
    @Environment(MenuBarModel.self) private var model
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("iCloud").font(.subheadline)
                Spacer()
                if model.sync != .notConfigured && !confirmDelete {
                    if deleting {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(T("Delete from iCloud…", "iCloud에서 지우기…")) { confirmDelete = true; deleteMessage = nil }
                            .controlSize(.small)
                    }
                }
            }
            Text(deleteMessage ?? detail).font(.caption).foregroundStyle(isError && deleteMessage == nil ? Brand.amber : .secondary)
                .fixedSize(horizontal: false, vertical: true)
            if confirmDelete {
                VStack(alignment: .leading, spacing: 6) {
                    Text(T("Delete the values this Mac put in your iCloud and stop sending? The iPhone keeps its history; its Mac cards keep their last values.",
                           "이 Mac이 내 iCloud에 올린 값을 지우고 보내기를 끌까요? iPhone의 기록은 남고, Mac 카드는 마지막 값을 그대로 보여 줍니다."))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(T("Cancel", "취소")) { confirmDelete = false }
                        Button(T("Delete", "지우기"), role: .destructive) {
                            confirmDelete = false
                            deleting = true
                            Task {
                                deleteMessage = await model.deleteFromICloud()
                                deleting = false
                            }
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.top, 4)
            }
        }
    }

    private var isError: Bool { if case .failed = model.sync { true } else { false } }

    private var detail: String {
        switch model.sync {
        case .notConfigured:
            T("This build isn't set up for iCloud.", "이 빌드는 iCloud가 설정되지 않았습니다.")
        case .sending:
            T("Sending…", "보내는 중…")
        case .failed(let message):
            message
        case .idle where model.sendItems.isEmpty:
            T("Turn on Send to iPhone on a card. Only percentages, reset times, plan names and a masked account name are sent, through your iCloud.",
              "카드에서 'iPhone으로 보내기'를 켜세요. 사용률·리셋 시각·플랜 이름·가린 계정 이름만 내 iCloud로 보냅니다.")
        case .idle:
            if let last = model.lastSent.values.max() {
                T("Sent \(UsagePresentation.ageText(last, now: model.now))", "보냄 \(UsagePresentation.ageText(last, now: model.now))")
            } else {
                T("Sends when values change.", "값이 바뀌면 보냅니다.")
            }
        }
    }
}

