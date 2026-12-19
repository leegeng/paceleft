import PaceLeftKit
import SwiftUI

/// The dashboard with made-up values, for a look at the app before a Mac sends anything. It has its
/// own model and temporary storage: nothing reaches the real accounts, history, widgets or iCloud.
struct SampleView: View {
    /// Made once, when the view appears: making it empties the sample's storage.
    @State private var model: AppModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if let model { DashboardView(isSample: true).environment(model) } else { Brand.background }
            // Stays on every screen of the sample, so its values can't be taken for real ones.
            HStack {
                Label("Sample data", systemImage: "eye").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.bordered)
            }
            .padding(.horizontal).padding(.vertical, 10)
            .background(Brand.surface)
        }
        .onAppear {
            if model == nil { model = AppModel(sample: ()) }
            model?.becameActive()
        }
        .onDisappear { model?.enteredBackground() }
    }
}

/// Where to get the Mac app. Sharing sends the link to the Mac, by AirDrop for example.
struct MacAppLink: View {
    private static var url: URL {
        URL(string: AppLanguage.current == .ko ? "https://paceleft.tynamics.com/ko/#install" : "https://paceleft.tynamics.com/#install")!
    }

    var body: some View {
        HStack(spacing: 4) {
            Link(destination: Self.url) { Text("Get PaceLeft for Mac").tapArea() }
            ShareLink(item: Self.url) { Image(systemName: "square.and.arrow.up").tapArea() }
                .accessibilityLabel("Send the link to your Mac")
        }
        .buttonStyle(.borderless)
    }
}

extension View {
    /// The smallest comfortable size to tap, for links that look smaller.
    func tapArea() -> some View { frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
}
