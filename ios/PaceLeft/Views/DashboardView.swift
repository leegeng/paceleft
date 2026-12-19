import PaceLeftKit
import SwiftUI

struct DashboardView: View {
    /// Inside the sample view, which shows its own label and has no settings.
    var isSample = false
    @Environment(AppModel.self) private var model
    @State private var showSample = false

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            ScrollView {
                LazyVStack(spacing: 12) {
                    if let error = model.startupError {
                        ContentUnavailableView("Can't Start", systemImage: "exclamationmark.triangle", description: Text(error))
                    }
                    // `-PaceLeftScreenshots` (DEBUG mock only) hides the badge for screenshots.
                    if model.isMock && !isSample && !ProcessInfo.processInfo.arguments.contains("-PaceLeftScreenshots") {
                        StatusBadge(text: String(localized: "Sample data"), tint: Brand.indigo).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !model.hasConnections && model.startupError == nil {
                        EmptyDashboard(openSettings: { model.showSettings = true }, openSample: { showSample = true })
                    }
                    ForEach(model.cards, id: \.connection.key) { card in
                        NavigationLink(value: card.connection.key) {
                            ProviderCard(connection: card.connection, state: card.state, now: model.now, style: model.chartStyle)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .background(Brand.background)
            .navigationTitle("PaceLeft")
            .navigationDestination(for: String.self) { ProviderDetailView(connectionKey: $0) }
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !isSample {
                        Button { model.showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if model.isRefreshing { ProgressView() }
                }
            }
            .sheet(isPresented: $model.showSettings) { SettingsView() }
            .fullScreenCover(isPresented: $showSample) { SampleView() }
            .alert("Notice", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.message ?? "")
            }
        }
    }
}

struct ProviderCard: View {
    let connection: Connection
    let state: ProviderState
    let now: Date
    var style: ChartStyle = .default

    var body: some View {
        let snapshot = state.snapshot
        let short = snapshot?.primary(.shortTerm)
        let long = snapshot?.primaryLongTerm
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ProviderDot(provider: state.provider)
                Text(state.provider.displayName).font(.headline)
                if let alias = connection.alias {
                    Text(alias).font(.subheadline).foregroundStyle(Brand.secondaryText).lineLimit(1)
                }
                if let plan = snapshot?.plan { StatusBadge(text: plan, tint: .secondary) }
                Spacer()
                if let status = UsagePresentation.statusText(state, now: now) {
                    StatusBadge(text: status, tint: state.statusTint)
                }
            }
            if snapshot == nil {
                Text(state.status == .ok ? String(localized: "No data") : String(localized: "No successful refresh yet."))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                if style == .ring {
                    HStack(alignment: .top, spacing: 12) {
                        if let short { RingMeter(window: short, title: UsagePresentation.kindLabel(short), now: now) }
                        if let long { RingMeter(window: long, title: UsagePresentation.kindLabel(long), now: now) }
                    }
                } else {
                    if let short { MeterRow(window: short, title: UsagePresentation.kindLabel(short), now: now) }
                    if let long { MeterRow(window: long, title: UsagePresentation.kindLabel(long), now: now) }
                }
                if short == nil && long == nil {
                    Text("No primary limits to show.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Text("Updated \(UsagePresentation.ageText(state.lastSuccessAt, now: now))")
                .font(.caption2).foregroundStyle(.tertiary)
            if state.status == .ok, let hint = UsagePresentation.updateHint(snapshot, now: now) {
                Label(hint, systemImage: "terminal").font(.caption).foregroundStyle(Brand.secondaryText)
            }
        }
        .padding()
        .brandCard()
        .contentShape(Rectangle())
    }
}

private struct EmptyDashboard: View {
    let openSettings: () -> Void
    let openSample: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            BrandMark(size: 56)
            Text("Know what's left.").font(.title3.weight(.semibold))
            Text("No accounts yet").font(.headline).foregroundStyle(Brand.secondaryText)
            Text("Usage comes from PaceLeft on your Mac, through your own iCloud. Turn on Send to iPhone for an account on your Mac, then choose it here.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Choose Accounts", action: openSettings).buttonStyle(.borderedProminent)
            VStack(spacing: 0) {
                MacAppLink()
                Button(action: openSample) {
                    Text("See a sample").font(.footnote).foregroundStyle(Brand.secondaryText).tapArea()
                }
            }
        }
        .padding(.vertical, 40)
    }
}
