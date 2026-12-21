# Security

Please report security problems privately to tynamics.team@gmail.com, not in a public issue. Say what is affected and how to reproduce it. Never include real tokens, sign-in files or unredacted CLI output.

Fixes go into the latest version on `main`.

## What PaceLeft promises

- It never asks for, reads or stores a provider's password, token, cookie or API key.
- It runs `codex` and `grok` only with fixed, read-only requests. `claude` is run only as `claude --version`, `claude auth status --json` (to tell accounts apart) and `claude -p "/usage"` with hooks, tools and MCP servers off.
- It changes one key, `statusLine`, in Claude Code's settings, only after showing you the change, and backs the file up first.
- Records from iCloud are checked for size, schema, provider, value ranges and time before use. Invalid ones are dropped.

A way around any of these is a security problem.
