#!/usr/bin/env bash
# postCreate.sh — runs ONCE after container create, after claude-code's
# postCreate has forwarded host credentials. Installs the context-mode plugin
# if claude is logged in; soft-skips otherwise.

set -euo pipefail

SCRIPT_TAG="claude-context-mode"

# Reuse claude-code's shared lib (guaranteed present via dependsOn).
CC_LIB="/usr/local/share/claude-code/_lib.sh"
if [[ ! -r "$CC_LIB" ]]; then
    printf '[claude-context-mode] ERROR: %s not found — claude-code dependency missing\n' "$CC_LIB" >&2
    exit 1
fi
# shellcheck source=src/claude-code/_lib.sh
. "$CC_LIB"

# Our options override anything claude-code's config.env set (sourced inside
# _lib.sh above) — source ours AFTER it.
if [[ -f /usr/local/share/claude-context-mode/config.env ]]; then
    # shellcheck disable=SC1091
    . /usr/local/share/claude-context-mode/config.env
fi

# shellcheck source=src/claude-context-mode/_lib_ctxmode.sh
. "$(dirname "$(readlink -f "$0")")/_lib_ctxmode.sh"

command -v jq >/dev/null 2>&1 || fail "jq is required but not installed"

resolve_target_paths
ctxmode_install
