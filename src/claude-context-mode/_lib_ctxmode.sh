#!/usr/bin/env bash
# _lib_ctxmode.sh — shared helpers for claude-context-mode lifecycle hooks.
#
# Sourced (NOT executed) by postCreate.sh and postStart.sh AFTER claude-code's
# _lib.sh has been sourced. Relies on these from claude-code's _lib.sh:
#   log / warn / fail, resolve_target_paths (-> TARGET_USER/TARGET_HOME/
#   TARGET_DIR/TARGET_CREDS), run_as_target.
# Does not set `set -euo pipefail` — that is the caller's responsibility.

# Resolve the claude binary usable by the target user.
ctxmode_claude_bin() {
    local bin="${TARGET_HOME}/.local/bin/claude"
    [[ -x "$bin" ]] || bin="/opt/claude-code/cache/claude"
    printf '%s' "$bin"
}

# Warn (never fail) if node is missing or older than 22.5 — context-mode needs
# Node >= 22.5 on Linux. The node dependsOn should satisfy this; this is a
# defensive runtime check only.
ctxmode_check_node() {
    if ! command -v node >/dev/null 2>&1; then
        warn "node not found on PATH — context-mode requires Node.js >= 22.5"
        return 0
    fi
    local v major minor
    v="$(node --version 2>/dev/null | sed 's/^v//')"
    major="${v%%.*}"
    if [[ "$v" == *.* ]]; then minor="${v#*.}"; minor="${minor%%.*}"; else minor=0; fi
    if [[ -z "$major" || ! "$major" =~ ^[0-9]+$ || ! "$minor" =~ ^[0-9]*$ ]]; then
        warn "could not parse node version '${v}' — context-mode requires >= 22.5"
        return 0
    fi
    if (( major < 22 )) || { (( major == 22 )) && (( minor < 5 )); }; then
        warn "node ${v} is older than required 22.5 — context-mode may not work"
    fi
}

# True (0) if the target user is logged in (forwarded OAuth credential present).
ctxmode_logged_in() {
    [[ -r "$TARGET_CREDS" ]] && \
        jq -e '.claudeAiOauth.accessToken and .claudeAiOauth.refreshToken' \
            "$TARGET_CREDS" >/dev/null 2>&1
}

# True (0) if the context-mode plugin already appears in `claude plugin list`.
ctxmode_already_installed() {
    local bin="$1"
    # Coarse match: any plugin name containing 'context-mode' counts as installed.
    # False-positive risk with third-party forks is accepted — it prevents a
    # double-install of the canonical plugin in the common case.
    # The list is read completely first: `grep -q` leaves at the first match, and
    # under `pipefail` the SIGPIPE of the writer would look like "not installed".
    local plugins
    plugins="$(run_as_target "$bin" plugin list 2>/dev/null)" || return 1
    grep -qi 'context-mode' <<< "$plugins"
}

# Idempotent install of the context-mode marketplace + plugin. Always returns 0
# (soft); logs/warns on the way. Requires resolve_target_paths to have run.
ctxmode_install() {
    local marketplace="${CTXMODE_MARKETPLACE:-mksglu/context-mode}"
    local bin; bin="$(ctxmode_claude_bin)"

    if [[ ! -x "$bin" ]]; then
        warn "no claude binary at ${bin} — skipping context-mode install"
        return 0
    fi

    if ! ctxmode_logged_in; then
        log "claude not logged in (no OAuth token at ${TARGET_CREDS}) — skipping context-mode install"
        return 0
    fi

    if ctxmode_already_installed "$bin"; then
        log "context-mode plugin already installed — nothing to do"
        return 0
    fi

    ctxmode_check_node

    log "adding marketplace: ${marketplace}"
    run_as_target "$bin" plugin marketplace add "$marketplace" \
        || warn "marketplace add failed for: ${marketplace}"

    log "installing plugin: context-mode@context-mode"
    if run_as_target "$bin" plugin install "context-mode@context-mode"; then
        log "context-mode installed — activates on the next claude session"
    else
        warn "plugin install failed for context-mode@context-mode"
    fi
    return 0
}
