<img src="docs/brand/PaceLeft_App_Icon.png" width="96" alt="PaceLeft app icon">

# PaceLeft

**Know what's left.** See how much of your Claude Code, Codex and Grok subscription limits remain, when they reset, and whether you're using them faster than an even pace. On your Mac's menu bar, and on your iPhone with a widget.

[한국어](README.ko.md)

<img src="docs/images/iphone.png" width="280" alt="PaceLeft on iPhone with sample data: a personal and a work Claude account, each with 5-hour and weekly gauges">

*Sample data.*

## What it does

- **5-hour and weekly limits** for Claude Code and Codex, and the weekly limit for Grok: percent left and time to reset.
- **Pace.** A tick on each gauge shows how much would be left now if you spread the limit evenly until the reset. Red means you're ahead of that pace.
- **Work and personal accounts stay apart.** Each account gets its own card, name and history.
- **iPhone app and widget.** Values travel from your Mac through your own iCloud. You choose which accounts to send and which to show.
- **No sign-in, no server.** PaceLeft never asks for a password, token or API key. It runs the command-line tools you already use and reads what they report.
- English and Korean.

## How it reads usage

| Service | Source on your Mac | When |
|---|---|---|
| Claude Code | `claude -p "/usage"`, and optionally its [status line](https://code.claude.com/docs/en/statusline) | Every 5 minutes, and while you use Claude Code in a terminal |
| Codex | `codex app-server` ([docs](https://learn.chatgpt.com/docs/app-server)) | Every 5 minutes |
| Grok | `grok usage --json` | Every 10 minutes |

None of these sends a model request, so checking doesn't use up your limits. Details, and what we don't know about each provider's terms, are in [docs/provider-access.md](docs/provider-access.md).

**Good to know**

- Claude values cover everything your account uses, including `claude -p` and the desktop app. Reading them needs the `claude` CLI, version 2.1.353 or later, signed in.
- The numbers are the percentages each service reports. They aren't token counts.
- iOS decides when widgets and background refreshes run, so an iPhone widget can lag behind your Mac.

## Install

**[Download PaceLeft for Mac](https://github.com/leegeng/paceleft/releases/latest/download/PaceLeft.zip)** (macOS 14 or later)

Open the zip, move `PaceLeft.app` to `/Applications`, and open it. Claude Code, Codex and Grok appear on their own if their CLIs are installed and signed in. See [docs/mac-app.md](docs/mac-app.md).

**Build the Mac app yourself** with Xcode (developed with Xcode 27.1), no Apple Developer account needed. The result is `mac/PaceLeftCollector/build/PaceLeft.app`:

```bash
mac/PaceLeftCollector/scripts/build-app.sh
```

**[Get the iPhone app on TestFlight](https://testflight.apple.com/join/N1jfQb4p)** (iOS 17 or later, free beta)

Install Apple's TestFlight app, then open the link on your iPhone. On the Mac, turn on **Send to iPhone** for an account; on the iPhone, turn the same account on in Settings, under *Mac*. Both devices need the same Apple Account. See [docs/mac-app.md](docs/mac-app.md#send-to-iphone). It isn't on the App Store yet.

To build the iPhone app yourself, see [docs/build.md](docs/build.md). A Mac app you download can't send to an iPhone app you build, so build both.

## Privacy

Usage is stored on your devices, and in your own iCloud if you turn on sending. Nothing goes to us: there is no PaceLeft server, analytics or crash reporting. See [PRIVACY.md](PRIVACY.md).

## Contributing

Bug reports and pull requests are welcome in English or Korean. Start with [CONTRIBUTING.md](CONTRIBUTING.md). Report security problems as described in [SECURITY.md](SECURITY.md).

## License and trademarks

[MIT](LICENSE). PaceLeft is an independent project. It isn't affiliated with, endorsed by or sponsored by Anthropic, OpenAI, xAI or Apple. Claude, Claude Code, Codex, ChatGPT, Grok, iPhone, Mac and iCloud are trademarks of their respective owners, used here only to say what PaceLeft works with.
