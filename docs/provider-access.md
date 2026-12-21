# How PaceLeft reads each provider

PaceLeft uses only what the tools installed on your Mac offer. It doesn't sign in, contact the providers' servers itself or read the tools' sign-in files.

**None of these providers has reviewed, approved or endorsed PaceLeft.** The points marked *unknown* are things we couldn't find in their documentation. Check the terms of your own plan, especially for a work account. An interface can change or stop at any time; PaceLeft then keeps the last values and shows how old they are.

## Claude Code

- **Interface:** two sources; the newer value is shown.
  - `claude -p "/usage" --output-format stream-json`, every 5 minutes, with hooks, tools and MCP servers off and no session saved. Claude Code answers it itself: in our checks it reported 0 model turns and $0.
  - Optional: the [status line](https://code.claude.com/docs/en/statusline), a documented feature. Claude Code runs a command you configure and passes it session details, including `rate_limits`.
- **What PaceLeft keeps:** percent used and reset time of the 5-hour and weekly limits.
- **Also runs:** `claude auth status --json`, at most once a minute, to tell accounts apart, and `claude --version` before each `/usage`.
- **Guard against using up limits:** `/usage` isn't run on versions older than 2.1.353, the first we checked. If a run ever reports a model turn or a cost, PaceLeft stops running it until Claude Code's version changes.
- **Side effect:** Claude Code may refresh its own caches in `~/.claude`, as on any start.
- **Limits:** needs a Claude subscription. Model-specific weekly limits aren't shown. In the status line, `rate_limits` is missing until a session's first reply, and on accounts without a subscription. The plan name isn't included.
- **Unknown:** we found no documentation of `/usage` in print mode or of the `usage_report` field PaceLeft reads, or whether Anthropic minds another app running it on a timer.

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
- Sending a small prompt to see the limits, because that uses them up. (`/usage` is a command, not a prompt to a model.)
