## Architecture

```
Build (install.sh, as root):
    Perl / R / Elixir / Bun installed (each toggle, default on; warn-and-continue)
    Lifecycle scripts + config.env staged to /usr/local/share/claude-context-mode/
    node/python/ruby/go/rust/php/dotnet provided via dependsOn (always present)

Container lifecycle (runs AFTER the claude-code Feature's hooks):
    postCreate ── if claude is logged in (forwarded OAuth credential present):
               ──   claude plugin marketplace add <marketplace>
               ──   claude plugin install context-mode@context-mode
               ── else: soft-skip (exit 0)
    postStart  ── same idempotent check + install (retry if host logged in later)
```

## Dependencies

This Feature `dependsOn`:

- `ghcr.io/kwitsch/devcontainer-features/claude-code` — forwards host OAuth
  credentials into the container and provides the shared `_lib.sh` this Feature
  reuses for target-user resolution. Installed and run **before** this Feature.
- `ghcr.io/devcontainers/features/{node,python,ruby,go,rust,php,dotnet}` — the
  language runtimes the context-mode sandbox executes. `node` is pinned to
  `lts`; context-mode requires **Node.js ≥ 22.5** (a runtime check warns if the
  resolved node is older). `php` is pinned to `8.5`: the php Feature always
  builds Xdebug, and Xdebug 3.5 does not support PHP 8.6, so `latest` fails.

Because `dependsOn` is static in the manifest, the runtimes it pulls in
(node/python/ruby/go/rust/php/dotnet) are always installed and cannot be toggled
off. Only the directly-installed runtimes (Perl, R, Elixir, Bun) have toggles.

## How edge cases are handled

| Scenario | Behavior |
|---|---|
| Claude Code not logged in at create time | `postCreate` soft-skips; `postStart` retries on the next start once credentials are present. |
| Plugin already installed | `claude plugin list` shows `context-mode` → idempotent no-op. |
| A runtime package is unavailable on the base image | `install.sh` warns and continues; that language is simply unavailable in the sandbox. |
| node older than 22.5 | Runtime check warns; install still attempted. |
| Target user differs from `vscode` | Resolved via claude-code's `resolve_target_paths` (auto-detect or `targetUser`). |
| `claude-code` `_lib.sh` missing | Hard fail — `dependsOn` makes its presence an invariant; a missing lib is a real misconfiguration. |

## Activation

`claude plugin install` takes effect on the **next** Claude Code session. The
Feature cannot restart Claude Code; open a new `claude` session (or run
`/reload-plugins`) to load context-mode. Verify with `/context-mode:ctx-doctor`.

## Files installed at build time

| Path | Purpose |
|---|---|
| `/usr/local/share/claude-context-mode/_lib_ctxmode.sh` | Shared install logic (sourced by lifecycle scripts). |
| `/usr/local/share/claude-context-mode/postCreate.sh` | Gated one-time plugin install. |
| `/usr/local/share/claude-context-mode/postStart.sh` | Idempotent retry install. |
| `/usr/local/share/claude-context-mode/config.env` | Persisted option values (`CLAUDE_TARGET_USER`, `CTXMODE_MARKETPLACE`). |
