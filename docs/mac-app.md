# Mac app

[한국어](ko/mac-app.md)

PaceLeft lives in the menu bar, without a Dock icon. The number there is the lowest percentage left among your current limits.

## First run

1. Put `PaceLeft.app` somewhere it will stay, such as `/Applications`, and open it. Claude Code will run a helper inside the app, so moving the app later breaks the status line until you install it again.
2. **Claude Code, Codex and Grok** appear on their own if `claude` (2.1.353 or later), `codex` or `grok` is installed and signed in.
3. Optional: to update Claude values between the 5-minute reads while you use it in a terminal, choose **Manage…** next to *Claude Code status line*, then **Install…**. PaceLeft shows the exact change before making it.

## The Claude Code status line

Installing changes only `statusLine` in `~/.claude/settings.json` (or in `$CLAUDE_CONFIG_DIR`). Key order and indentation may change, because the file is written again. The file is backed up first.

- If you had a status line, it keeps running with the same input, and you see its output as before. Without one, you see a short line such as `PaceLeft · 5h 24% used · wk 41% used`.
- **Restore Previous…** puts your old status line back. If someone changed it after PaceLeft was installed, PaceLeft leaves it alone.
- If another tool takes over the status line, the panel says so. Install again to run both, or keep the other one.

## Accounts

Each account gets its own card, told apart by the account and organization its CLI reports. If that can't be read, the card has no account name; PaceLeft doesn't guess. An account with no new values for a day can be removed from the list with ×; its history stays.

## Send to iPhone

Each card has a **Send to iPhone** switch, off at first. It appears only in builds set up for iCloud ([build.md](build.md)). Turning it off deletes that account's values from iCloud. **Delete from iCloud…** removes everything this Mac sent.

On the iPhone, open Settings and turn on the accounts you want under *Mac*. The time shown is when your Mac read the value, not when it arrived.

## Command line

The helper also works on its own:

```bash
/Applications/PaceLeft.app/Contents/MacOS/paceleft-collector help
```

| Command | What it does |
|---|---|
| `claude` | Read Claude Code's limits with `/usage` |
| `codex [--watch]` | Read Codex limits once, or keep reading on updates |
| `grok` | Read Grok's weekly limit |
| `show` | Print the latest stored values |
| `claude-install [--yes]` | Set the status line. Without `--yes`, only shows what would happen |
| `claude-uninstall [--yes]` | Put the previous status line back |

## Remove PaceLeft

1. Choose **Manage… → Restore Previous…** for the status line.
2. Choose **Delete from iCloud…** if you used it.
3. Quit and delete the app.
4. Delete `~/Library/Application Support/PaceLeft` to remove the history and backups.
