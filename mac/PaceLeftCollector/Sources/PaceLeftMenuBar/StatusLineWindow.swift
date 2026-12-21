import PaceLeftKit
import AppKit
import CollectorCore
import SwiftUI

/// Installs or removes the Claude Code status line hookup. Always shows the exact `statusLine`
/// change first; applies it only when the user confirms. Every change backs up the settings file.
struct StatusLineWindow: View {
    static let id = "statusline"

    @Environment(MenuBarModel.self) private var model
    @State private var pending: Pending?
    @State private var message: String?
    @State private var isError = false

    enum Pending { case install, uninstall }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(T("Claude Code Status Line", "Claude Code 상태 표시줄")).font(.title3.weight(.semibold))
            Text(T("""
                   Optional: Claude values also update between PaceLeft's 5-minute reads while you use \
                   Claude Code in a terminal. Claude Code passes your plan's usage limits to its status line command. PaceLeft \
                   saves only the usage percentages and reset times from it, then runs your previous \
                   status line command with the same input, so what you see in Claude Code stays the same.
                   """, """
                   선택 사항입니다. 터미널에서 Claude Code를 쓰는 동안 5분을 기다리지 않고 값이 갱신됩니다. \
                   Claude Code는 플랜 사용 한도를 상태 표시줄 명령에 전달합니다. PaceLeft는 그중 사용률과 \
                   리셋 시각만 저장하고, 원래 쓰던 상태 표시줄 명령을 같은 입력으로 실행합니다. 그래서 \
                   Claude Code에서 보이는 줄은 그대로입니다.
                   """))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            stateRow

            if let pending { previewSection(pending) }

            if let message {
                Text(message).font(.callout)
                    .foregroundStyle(isError ? Brand.amber : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button(T("Open Backups Folder", "백업 폴더 열기")) {
                    try? FileManager.default.createDirectory(at: model.installer.files.backupDirectory,
                                                             withIntermediateDirectories: true)
                    NSWorkspace.shared.open(model.installer.files.backupDirectory)
                }
                Spacer()
                actionButtons
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { model.reload(); pending = nil; message = nil }
    }

    @ViewBuilder private var stateRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(T("Status:", "상태:")).font(.callout.weight(.medium))
            switch model.statusLine {
            case .installed(let executable, let chains):
                VStack(alignment: .leading, spacing: 2) {
                    Text(chains ? T("Installed · your previous status line still runs", "설치됨 · 원래 상태 표시줄도 함께 실행")
                                : T("Installed · shows a short PaceLeft line", "설치됨 · PaceLeft 요약 줄 표시"))
                    if let bundled = model.bundledCollector, bundled != executable {
                        Text(T("Uses a collector outside this app: \(executable)",
                               "이 앱 밖의 수집기를 사용 중: \(executable)"))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            case .notInstalled(let other):
                VStack(alignment: .leading, spacing: 2) {
                    Text(other ? T("Not installed · another status line is set", "설치 안 됨 · 다른 상태 표시줄이 설정되어 있음")
                               : T("Not installed", "설치 안 됨"))
                    if model.statusLineReplaced {
                        Text(T("PaceLeft was installed and later replaced. Installing again keeps the current status line running after PaceLeft.",
                               "PaceLeft가 설치되어 있다가 다른 것으로 바뀌었습니다. 다시 설치하면 지금 상태 표시줄을 PaceLeft 뒤에서 그대로 실행합니다."))
                            .font(.caption).foregroundStyle(Brand.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .unreadable:
                Text(T("Claude Code settings can't be read", "Claude Code 설정을 읽을 수 없음"))
            }
        }
        .font(.callout)
    }

    @ViewBuilder private func previewSection(_ pending: Pending) -> some View {
        let result = pending == .install ? model.previewInstall() : model.previewUninstall()
        switch result {
        case .success(let preview):
            VStack(alignment: .leading, spacing: 6) {
                Text(T("This changes only `statusLine` in \(preview.settingsPath). Key order and indentation may change; a backup is saved first.",
                       "\(preview.settingsPath)의 `statusLine`만 바꿉니다. 키 순서와 들여쓰기는 바뀔 수 있고, 먼저 백업합니다."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 10) {
                    codeBox(T("Now", "지금"), preview.before)
                    codeBox(T("After", "변경 후"), preview.after)
                }
            }
        case .failure(let error):
            Text(MenuBarModel.message(for: error)).font(.callout).foregroundStyle(Brand.amber)
        }
    }

    private func codeBox(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold))
            ScrollView {
                Text(text).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var actionButtons: some View {
        if let pending {
            Button(T("Cancel", "취소")) { self.pending = nil }
            Button(pending == .install ? T("Install", "설치") : T("Restore", "되돌리기")) {
                let result = pending == .install ? model.installStatusLine() : model.uninstallStatusLine()
                switch result {
                case .success(let text): message = text; isError = false
                case .failure(let error): message = MenuBarModel.message(for: error); isError = true
                }
                self.pending = nil
            }
            .keyboardShortcut(.defaultAction)
        } else {
            switch model.statusLine {
            case .installed(let executable, _):
                if let bundled = model.bundledCollector, bundled != executable {
                    Button(T("Use This App's Collector…", "이 앱의 수집기로 바꾸기…")) { start(.install) }
                }
                Button(T("Restore Previous…", "이전으로 되돌리기…")) { start(.uninstall) }
            case .notInstalled:
                Button(T("Install…", "설치…")) { start(.install) }
                    .keyboardShortcut(.defaultAction)
            case .unreadable:
                EmptyView()
            }
        }
    }

    private func start(_ action: Pending) {
        message = nil
        pending = action
    }
}
