# How PaceLeft reads each provider

PaceLeft uses only what the tools installed on your Mac offer. It doesn't sign in, contact the providers' servers itself or read the tools' sign-in files.

**None of these providers has reviewed, approved or endorsed PaceLeft.** The points marked *unknown* are things we couldn't find in their documentation. Check the terms of your own plan, especially for a work account. An interface can change or stop at any time; PaceLeft then keeps the last values and shows how old they are.

## Claude Code

- **Interface:** the [status line](https://code.claude.com/docs/en/statusline), a documented feature. Claude Code runs a command you configure and passes it session details, including `rate_limits`.
- **What PaceLeft keeps:** percent used and reset time of the 5-hour and weekly limits.
- **Also runs:** `claude auth status --json`, at most once a minute while the status line runs, to tell accounts apart.
- **Limits:** updates only while the CLI runs. `rate_limits` is missing until a session's first reply, and on accounts without a subscription. The plan name isn't included.

## Codex

- **Interface:** [`codex app-server`](https://learn.chatgpt.com/docs/app-server), a documented local JSON-RPC interface.
- **Methods called:** `initialize`, `account/rateLimits/read` and `account/read` (without refreshing the token). The code refuses any other method.
- **What PaceLeft keeps:** plan, percent used and reset time of each limit.
- **Unknown:** whether OpenAI permits this for commercial or hosted use. PaceLeft is meant for looking at your own account on your own Mac.

## Grok

- **Interface:** `grok usage --json`, described in the user guide that comes with the Grok CLI.
- **Also runs:** `grok whoami --format json`, to tell accounts apart.
- **What PaceLeft keeps:** plan, percent used and reset time of the weekly limit.
- **Side effect:** each run leaves a log file of about 2 KB in `~/.grok`. PaceLeft doesn't touch those files.
- **Unknown:** whether xAI minds another app running this command on a timer.

## Not supported, on purpose

- Signing in with a provider's OAuth client, or reusing a CLI's token.
- Reading browser cookies or scraping web pages.
- Sending a small prompt to see the limits, because that uses them up.
