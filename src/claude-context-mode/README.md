
# Claude context-mode Plugin + Sandbox Runtimes (claude-context-mode)

Installs the context-mode Claude Code plugin (marketplace + plugin) once Claude Code is logged in, and provisions all language runtimes its sandbox executor supports. Depends on the claude-code Feature (host-credentials bridge) and the official language Features; runs after them. Perl/R/Elixir/Bun are installed directly and can be toggled off; node/python/ruby/go/rust/php/dotnet come via dependsOn and are always present.

## Example Usage

```json
"features": {
    "ghcr.io/kwitsch/devcontainer-features/claude-context-mode:0": {}
}
```

## Options

| Options Id | Description | Type | Default Value |
|-----|-----|-----|-----|
| targetUser | Container user that owns the plugin install. Empty (default) auto-detects the first non-root login-capable user (lowest UID >= 1000 with a real shell) — same semantics as the claude-code Feature. | string | - |
| marketplace | Marketplace reference passed to `claude plugin marketplace add`. Override to pin a fork or mirror. The installed plugin id stays context-mode@context-mode. | string | mksglu/context-mode |
| installPerl | Install the Perl runtime (apt) so the context-mode sandbox can run Perl. No-op if perl is already present. | boolean | true |
| installR | Install the R runtime (apt r-base) so the context-mode sandbox can run R. | boolean | true |
| installElixir | Install the Elixir runtime (apt, pulls Erlang) so the context-mode sandbox can run Elixir. Distro packages may lag the latest Elixir release. | boolean | true |
| installBun | Install Bun via its official installer to /usr/local. context-mode auto-detects Bun for faster JS/TS sandbox execution. | boolean | true |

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


---

_Note: This file was auto-generated from the [devcontainer-feature.json](devcontainer-feature.json).  Add additional notes to a `NOTES.md`._
