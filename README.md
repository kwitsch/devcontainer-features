# Dev Container Features

This repository publishes a collection of [dev container Features](https://containers.dev/implementors/features/) to GHCR following the [Features distribution specification](https://containers.dev/implementors/features-distribution/).

## Features

### `claude-code`

A Claude Code installer plus host-credentials bridge for dev containers. The Feature pre-warms the Claude Code binary at image build time, runs `claude install` per target user on `onCreate`, forwards host OAuth credentials on `postCreate`, and patches workspace trust / settings on every `postStart`.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
    "features": {
        "ghcr.io/kwitsch/devcontainer-features/claude-code:0": {
            "channel": "latest",
            "defaultMode": "auto",
            "remoteControl": true
        }
    }
}
```

Selected options (full list in [`src/claude-code/devcontainer-feature.json`](src/claude-code/devcontainer-feature.json)):

| Option | Default | Description |
|---|---|---|
| `targetUser` | `""` (auto-detect) | Container user that should own credentials and run `claude install`. Empty = first non-root login-capable user (lowest UID ≥ 1000). |
| `channel` | `""` (host wins) | `claude install <channel>` — `stable` or `latest`. Empty (default) reads the host's `~/.claude/settings.json` `autoUpdatesChannel` (written by `claude install` on the host); falls back to `latest` when the host setting is absent or the bind mount is unavailable (Codespaces prebuild). |
| `defaultMode` | `""` (host wins) | `permissions.defaultMode` in `~/.claude/settings.json`. Empty (default) mirrors the host's `permissions.defaultMode` from `~/.claude/settings.json` when present, leaving the container setting untouched if the host has none; set explicitly to override the host value. `auto` also writes `skipAutoPermissionPrompt=true` to pre-accept the one-time opt-in dialog; `bypassPermissions` also writes `skipDangerousModePermissionPrompt=true`. |
| `remoteControl` | `true` | Sets `remoteControlAtStartup=true` in `~/.claude/settings.json` (where Claude Code ≥ 2.1.83 reads it) and `remoteDialogSeen=true` in `~/.claude.json` so every interactive `claude` session auto-registers for Remote Control without prompting. |
| `remoteControlServer` | `false` | Spawns `claude remote-control --spawn worktree` as a long-running daemon (workspace must be a git repo). |
| `marketplaces` | `""` | Comma-separated list passed to `claude plugin marketplace add <item>` (e.g. `anthropics/claude-code,my-org/internal`). |
| `plugins` | `""` | Comma-separated `<plugin>@<marketplace>` items passed to `claude plugin install`. |
| `forwardHostOnboarding` | `true` | Carry the host's first-run wizard state (`theme`, `tipsHistory`, `firstStartTime`, `editorMode`, …) into the container so `claude` skips the theme picker / onboarding on first invocation. |
| `theme` | `""` (host wins) | Theme written to `~/.claude.json`. Empty (default) preserves whatever `forwardHostOnboarding` copied from the host; set explicitly to force a theme. Final safety net forces `"dark"` if no value is set anywhere (host has no `.claude.json`, option not set), so the picker is guaranteed not to appear. |
| `claudeMd` | `""` | Literal markdown prepended to the container's `~/.claude/CLAUDE.md` (user-level memory). Empty (default) contributes nothing; combine with `hostClaudeMerge=true` to mirror the host CLAUDE.md verbatim, or set explicitly to add container-specific instructions. Re-applied on every `postStart` — container-side edits are overwritten when the computed body differs. |
| `hostClaudeMerge` | `true` | When the host's `~/.claude/CLAUDE.md` is readable via the bind mount, its content is appended after the `claudeMd` block (separated by a blank line). Silently skipped when the host file is absent. Set to `false` together with `claudeMd=""` to disable the helper entirely. |
| `useHostStatusbar` | `true` | Mirrors the host's `~/.claude/settings.json` `statusLine` into the container and symlinks the referenced `.claude/` script from the read-only host mount. Since the container user differs from the host user, an absolute host-home command path (`/home/<hostuser>/.claude/…`, the form `/statusline` writes) is rewritten to the container path so the status line resolves; `~/` and `$HOME/` tokens are left as-is. Strict mirror: `false` (or a host without `statusLine`) removes the key. |

The Feature also declares `anthropic.claude-code` in `customizations.vscode.extensions`, so VS Code Remote / Codespaces / Cursor install the extension automatically on attach (no Feature option — declarative path via the IDE's own marketplace integration; non-VS-Code hosts ignore the hint).

> **Host requirement:** the Feature reads host OAuth tokens via bind mounts of `$HOME/.claude.json` and `$HOME/.claude/` (the lifecycle scripts only read from them — the Feature manifest cannot declare them `readonly` at the OS level, see [`NOTES.md`](src/claude-code/NOTES.md)). **macOS hosts are not supported** (Claude Code stores tokens in the Keychain, not on disk). On **Windows hosts**, open the project via VS Code's Remote-WSL extension (Claude Code lives inside the WSL distro, not under `%USERPROFILE%`) — see [`NOTES.md`](src/claude-code/NOTES.md#windows-hosts-use-remote-wsl). See [`NOTES.md`](src/claude-code/NOTES.md) for full platform compatibility and edge-case behavior.

### `claude-context-mode`

Installs the [context-mode](https://github.com/mksglu/context-mode) Claude Code plugin once the container is logged in, and provisions all language runtimes its sandbox executor supports. Depends on the `claude-code` Feature (host-credentials bridge) and the official `node`/`python`/`ruby`/`go`/`rust`/`php`/`dotnet` Features (auto-installed via `dependsOn` — always present). Requires Node.js ≥ 22.5, satisfied by the `node:lts` `dependsOn` pin.

```jsonc
{
    "image": "mcr.microsoft.com/devcontainers/base:ubuntu",
    "features": {
        "ghcr.io/kwitsch/devcontainer-features/claude-context-mode:0": {}
    }
}
```

Selected options (full list in [`src/claude-context-mode/devcontainer-feature.json`](src/claude-context-mode/devcontainer-feature.json)):

| Option | Default | Description |
|---|---|---|
| `targetUser` | `""` (auto-detect) | Container user that owns the plugin install. Empty = first non-root login-capable user (lowest UID ≥ 1000 with a real shell) — same semantics as the `claude-code` Feature. |
| `marketplace` | `mksglu/context-mode` | Marketplace reference passed to `claude plugin marketplace add`. Override to pin a fork or mirror. The installed plugin id stays `context-mode@context-mode`. |
| `installPerl` | `true` | Install the Perl runtime (apt) so the context-mode sandbox can run Perl. No-op if perl is already present. |
| `installR` | `true` | Install the R runtime (apt `r-base`) so the context-mode sandbox can run R. |
| `installElixir` | `true` | Install the Elixir runtime (apt, pulls Erlang) so the context-mode sandbox can run Elixir. Distro packages may lag the latest Elixir release. |
| `installBun` | `true` | Install Bun via its official installer to `/usr/local`. context-mode auto-detects Bun for faster JS/TS sandbox execution. |

The plugin install is gated on the container being logged in: `postCreate` soft-skips if no forwarded OAuth credential is present and `postStart` retries idempotently on every subsequent start. Once installed, open a new `claude` session (or run `/reload-plugins`) to activate context-mode. Verify the installation with `/context-mode:ctx-doctor`.

> **Prerequisite:** the `claude-code` Feature must be included in the same `devcontainer.json`. It is pulled in automatically via `dependsOn`, but OAuth credential forwarding (host bind mounts) only works when `claude-code` is also explicitly listed with its `mounts` in scope — see [`src/claude-code/NOTES.md`](src/claude-code/NOTES.md).

## Repository structure

```
├── src
│   ├── claude-code
│   │   ├── devcontainer-feature.json   # Manifest: options, mounts, lifecycle hooks
│   │   ├── install.sh                  # Build-time: cache binary, install tooling
│   │   ├── onCreate.sh                 # Per-user `claude install` (prebuild-cacheable)
│   │   ├── postCreate.sh               # Forward host credentials + plugin setup
│   │   ├── postStart.sh                # Token refresh + trust + optional daemon
│   │   ├── _lib.sh                     # Shared helpers (target-user detection, etc.)
│   │   └── NOTES.md                    # Merged into the generated README on release
│   └── claude-context-mode
│       ├── devcontainer-feature.json   # Manifest: options, dependsOn, lifecycle hooks
│       ├── install.sh                  # Build-time: Perl/R/Elixir/Bun + stage scripts
│       ├── postCreate.sh               # Gated one-time plugin install
│       ├── postStart.sh                # Idempotent retry install on every start
│       ├── _lib_ctxmode.sh             # Shared install logic (sourced by lifecycle scripts)
│       └── NOTES.md                    # Merged into the generated README on release
└── test
    └── claude-code
        ├── scenarios.json              # Scenario configs (bypass, no-extras, …)
        ├── test.sh                     # Default (autogenerated) test
        └── <scenario>.sh               # One assertion script per scenarios.json key
```

## Testing locally

```bash
npm install -g @devcontainers/cli

# Autogenerated default test (defaults only):
devcontainer features test --skip-scenarios -f claude-code \
    -i mcr.microsoft.com/devcontainers/base:ubuntu .

# Scenario tests (from test/claude-code/scenarios.json):
devcontainer features test -f claude-code \
    --skip-autogenerated --skip-duplicated .
```

The CI matrix in [`.github/workflows/test.yaml`](.github/workflows/test.yaml) runs both modes against `mcr.microsoft.com/devcontainers/base:ubuntu` and `mcr.microsoft.com/devcontainers/base:debian` on every push/PR. Vanilla `debian`/`ubuntu` base images have no non-root user, which the target-user auto-detection requires, so they are intentionally not in the matrix.

## Releasing

Publishing is **manual**: trigger the [`Release dev container features & Generate Documentation`](.github/workflows/release.yaml) workflow (`workflow_dispatch`, `main` only). It does two things:

1. Publishes all Features to GHCR (e.g. `ghcr.io/kwitsch/devcontainer-features/claude-code:<version>`, `ghcr.io/kwitsch/devcontainer-features/claude-context-mode:<version>`, plus `:latest` and majors), and a collection-level metadata package at `ghcr.io/kwitsch/devcontainer-features`.
2. Opens an automated PR with regenerated `src/<feature>/README.md` files (synthesized from each manifest + `NOTES.md`).

Bump `"version"` in the relevant `src/<feature>/devcontainer-feature.json` per [semver](https://containers.dev/implementors/features/#versioning) for every release.

### Prerequisites

- **Workflow permissions** — enable *Allow GitHub Actions to create and approve pull requests* in **Settings → Actions → General → Workflow permissions** so the documentation-update PR can be opened.
- **Package visibility** — GHCR packages publish as `private` by default. To stay on the free tier, flip each Feature's package to `public` after its first release (e.g. `https://github.com/users/kwitsch/packages/container/devcontainer-features%2Fclaude-code/settings`, `https://github.com/users/kwitsch/packages/container/devcontainer-features%2Fclaude-context-mode/settings`).

## License

[MIT](LICENSE)
