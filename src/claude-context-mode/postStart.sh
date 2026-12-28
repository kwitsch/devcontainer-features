#!/usr/bin/env bash
# postStart.sh — runs on EVERY container start. Idempotent retry of the
# context-mode install: covers the case where the host logged in only after
# the container was created (postCreate already ran without credentials).

set -euo pipefail

SCRIPT_TAG="claude-context-mode"

CC_LIB="/usr/local/share/claude-code/_lib.sh"
if [[ ! -r "$CC_LIB" ]]; then
    printf '[claude-context-mode] ERROR: %s not found — claude-code dependency missing\n' "$CC_LIB" >&2
    exit 1
fi
# shellcheck source=src/claude-code/_lib.sh
. "$CC_LIB"

if [[ -f /usr/local/share/claude-context-mode/config.env ]]; then
    # shellcheck disable=SC1091
    . /usr/local/share/claude-context-mode/config.env
fi

# shellcheck source=src/claude-context-mode/_lib_ctxmode.sh
. "$(dirname "$(readlink -f "$0")")/_lib_ctxmode.sh"

command -v jq >/dev/null 2>&1 || { warn "jq not found — skipping"; exit 0; }

resolve_target_paths
ctxmode_install
