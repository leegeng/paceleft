# Privacy

[한국어](docs/ko/privacy.md)

PaceLeft has no server, account, analytics, advertising or crash reporting. Its developers receive nothing from your use of it.

## What is stored on your Mac

In `~/Library/Application Support/PaceLeft/Collector`, readable only by your user:

- Plan name, percent used, reset time and observation time for each limit, with a history.
- For each account, a hash made with a random value, and a masked label such as `jo***@example.com`, with the organization's name in front if there is one. The random value is stored here too. It leaves your Mac only if you turn on sending to the iPhone, and then goes only to your own iCloud (see below).
- If you use PaceLeft on several Macs: random values this Mac used before, which hash belongs to which earlier one, and a backup of this folder's data from before a change.
- Your previous Claude Code status line, and backups of Claude Code's settings file from before each change PaceLeft made. Those backups hold whatever your settings file held.

PaceLeft doesn't read the CLIs' sign-in files, tokens or cookies, and doesn't store prompts, replies, file paths, costs or full email addresses. Claude Code's `/usage` output and status line input hold more than the limits; PaceLeft keeps only the limits. It hands the status line input to your previous status line command, if you had one.

## What goes to iCloud

Nothing, until you turn on **Send to iPhone** for an account. Then the latest values for that account go to your own iCloud private database, in an encrypted field: the values above, the masked account label and hash, your Mac's name and a random id for it. The random value used for the hashes is stored there in the same way, so that all your Macs on the same iCloud account recognize the same account. The developers can't read your private database.

Turning an account off deletes its record. **Delete from iCloud…** deletes everything that Mac put there. The shared random value is deleted too, unless another of your Macs still has data there.

## What is stored on your iPhone

The values you chose to show, their history for up to a year, your account names, and a log of when refreshes ran. The log has no account names or usage values. You can delete the history, cache and log in Settings.

## Other services

The command-line tools PaceLeft runs (`codex`, `grok`, `claude`) contact their own services with their own sign-in, under those companies' privacy policies. Apple runs iCloud.

## Contact

tynamics.team@gmail.com
