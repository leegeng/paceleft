# Contributing

Issues and pull requests are welcome in English or Korean. For a larger change, open an issue first.

## Layout

| Path | What it is |
|---|---|
| `ios/PaceLeftKit` | Shared Swift package: models, normalizers, history, iCloud sync, display rules |
| `ios/PaceLeft`, `ios/PaceLeftWidgets` | iPhone app and widget |
| `mac/PaceLeftCollector` | Mac collector, command-line tool and menu bar app (SwiftPM) |
| `mac/PaceLeftMac.xcodeproj` | Signed Mac app with iCloud |
| `fixtures` | Synthetic CLI output used by tests |

## Test

```bash
swift test --package-path ios/PaceLeftKit
```

```bash
swift test --package-path mac/PaceLeftCollector
```

GitHub runs both on every pull request, and builds the iPhone app and widget.

To look at the iPhone app without a Mac or iCloud, tap **See a sample** on the empty screen. A Debug build with the launch argument `-PaceLeftMock` uses the same data for the whole app, settings included.

To draw the Mac panel and status line window as images, build the package and run:

```bash
mac/PaceLeftCollector/.build/debug/PaceLeftMenuBar --render /tmp/paceleft
```

## Rules

- **No credentials.** Code that reads sign-in files, browser data or another app's Keychain items, or signs in to a provider, won't be merged.
- **No usage spent.** Checking limits must not send a model request.
- **No guessed values.** Show a missing or unreadable value as missing. Never turn it into 0.
- **No new servers or analytics.**
- Never commit real CLI output, account details or `ios/Config/Local.xcconfig`. Fixtures must be synthetic.
- Every string on screen needs English and Korean. If you can only write one, say so in the pull request.

## Adding a provider

Open an issue with a link to the provider's documentation for a command that reports subscription limits locally, using the tool's own sign-in. See [docs/provider-access.md](docs/provider-access.md).
