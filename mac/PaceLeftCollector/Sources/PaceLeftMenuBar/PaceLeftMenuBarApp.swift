import PaceLeftKit
import AppKit
import SwiftUI

/// PaceLeft for the Mac menu bar. Shows what the collector observed through the
/// providers' own CLIs and manages the Claude Code status line hookup.
@main
struct PaceLeftMenuBarApp: App {
    @State private var model = MenuBarModel()

    init() {
        #if DEBUG
        // `PaceLeftMenuBar --render <dir>`: writes the panel and status line window as PNGs
        // (English and Korean) for layout checks, then quits. Debug builds only.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            DebugRender.run(to: URL(fileURLWithPath: args[i + 1]))
            print("Panel at minimum size: \(DebugRender.minimumPanelSize())")
            exit(0)
        }
        #endif
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView()
                .environment(model)
        } label: {
            MenuBarLabel(percent: model.menuBarPercent)
        }
        .menuBarExtraStyle(.window)

        Window(Text(T("Claude Code Status Line", "Claude Code 상태 표시줄")), id: StatusLineWindow.id) {
            StatusLineWindow()
                .environment(model)
        }
        .windowResizability(.contentSize)
    }
}

private struct MenuBarLabel: View {
    let percent: Int?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "gauge.with.dots.needle.67percent")
            if let percent { Text("\(percent)%").monospacedDigit() }
        }
        .accessibilityLabel(Text(percent.map { T("PaceLeft, lowest remaining \($0)%", "PaceLeft, 가장 적게 남은 사용량 \($0)%") }
                                 ?? "PaceLeft"))
    }
}

#if DEBUG
@MainActor
enum DebugRender {
    /// The panel's size when its window asks for as little as possible, as the menu bar window does.
    /// The images leave out the panel's scroll view, so a collapsed panel shows only here.
    static func minimumPanelSize() -> CGSize {
        let host = NSHostingController(rootView: PanelView().environment(MenuBarModel()))
        let window = NSWindow(contentViewController: host)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        return host.sizeThatFits(in: .zero)
    }

    static func run(to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = MenuBarModel()
        for language in AppLanguage.allCases {
            AppLanguage.$override.withValue(language) {
                write(PanelContent().environment(model), "panel-\(language.rawValue)", directory)
                write(StatusLineWindow().environment(model), "statusline-\(language.rawValue)", directory)
            }
        }
    }

    private static func write(_ view: some View, _ name: String, _ directory: URL) {
        for (scheme, suffix) in [(ColorScheme.dark, "dark"), (.light, "light")] {
            let renderer = ImageRenderer(content: view
                .environment(\.colorScheme, scheme)
                .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96)))
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            try? png.write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
        }
    }
}
#endif
