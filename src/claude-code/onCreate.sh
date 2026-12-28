#!/usr/bin/env bash
# onCreate.sh — lifecycle hook, runs ONCE at container create.
#
# In prebuild workflows (e.g. Codespaces prebuilds) this script already runs
# in the prebuild job and the result is baked into the prebuild image. In
# local dev containers it runs directly before postCreate.
#
# Preconditions (provided by the Feature):
#   - /opt/claude-code/cache/claude exists (from install.sh)
#   - CLAUDE_TARGET_USER optionally set; auto-detection otherwise
#
# Channel resolution (see resolve_release_channel in _lib.sh):
#   Feature option CLAUDE_CHANNEL -> host settings -> fallback "latest".
#   The prebuild path (no host mount) uses the fallback; a reinstall is not
#   necessary as long as autoUpdates are active.
#
# Effect:
#   - Runs `claude install <channel>` as the target user.
#   - Creates ~/.local/bin/claude (symlink) +
#     ~/.local/share/claude/versions/<v>/ (binary).
#   - Configures the shell integration (PATH entry in ~/.bashrc or similar).

set -euo pipefail

SCRIPT_TAG="claude-bootstrap"
# shellcheck source=src/claude-code/_lib.sh
. "$(dirname "$(readlink -f "$0")")/_lib.sh"

CC_CACHE_BIN="/opt/claude-code/cache/claude"
CC_CHANNEL="$(resolve_release_channel)"

resolve_target_paths

TARGET_LAUNCHER="${TARGET_HOME}/.local/bin/claude"

if [[ ! -x "$CC_CACHE_BIN" ]]; then
    fail "${CC_CACHE_BIN} not found or not executable — did Feature install.sh run?"
elif [[ -x "$TARGET_LAUNCHER" ]]; then
    log "claude already installed at ${TARGET_LAUNCHER} — skipping bootstrap"
else
    log "running 'claude install ${CC_CHANNEL}' as ${TARGET_USER}"
    run_as_target "$CC_CACHE_BIN" install "$CC_CHANNEL"
fi
