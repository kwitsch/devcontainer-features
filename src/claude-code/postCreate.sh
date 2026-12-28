#!/usr/bin/env bash
# postCreate.sh — lifecycle hook, runs ONCE at container create (after
# onCreate and the workspace mount, with the host bind mount available).
#
# Task: write credentials + a minimal .claude.json from the host mount to
# the target user's home. The `claude install` step lives in onCreate.sh
# (prebuild-cacheable).

set -euo pipefail

SCRIPT_TAG="claude-setup"
# shellcheck source=src/claude-code/_lib.sh
. "$(dirname "$(readlink -f "$0")")/_lib.sh"

HOST_DIR="${HOST_CLAUDE_MOUNT:-/host_claude}"
HOST_CREDS="${HOST_DIR}/.claude/.credentials.json"
HOST_JSON="${HOST_DIR}/.claude.json"

# --- Prerequisites ---------------------------------------------------------
command -v jq >/dev/null 2>&1 || fail "jq is required but not installed"

resolve_target_paths

# --- Workspace trust (independent of host credentials) --------------------
# Before the soft-exit path, so that the trust dialog is suppressed without
# host credentials too (the first claude call would hang at it otherwise).
apply_workspace_trust

# --- User CLAUDE.md (independent of host credentials) ---------------------
# Also before the soft exit, so that the claudeMd option works without a
# host login. The host merge branch checks -r itself and is skipped if not.
apply_user_claude_md

# --- Validate host mount ---------------------------------------------------
[[ -r "$HOST_CREDS" ]] || { log "no host credentials at ${HOST_CREDS} — skipping"; exit 0; }
[[ -r "$HOST_JSON"  ]] || { log "no ${HOST_JSON} — skipping";                       exit 0; }

if ! jq -e '.claudeAiOauth.accessToken and .claudeAiOauth.refreshToken' \
        "$HOST_CREDS" >/dev/null 2>&1; then
    warn "credentials file malformed or tokens missing — skipping"
    exit 0
fi

if ! jq -e . "$HOST_JSON" >/dev/null 2>&1; then
    warn "${HOST_JSON} is not valid JSON — skipping"
    exit 0
fi

# --- Build minimal .claude.json ------------------------------------------
# Basis: account + onboarding flag. Without further fields this is NOT enough
# to suppress the first-run wizard — Claude Code shows the theme picker if
# .theme is missing, and possibly tip dialogs if .tipsHistory is empty.
extracted_json="$(jq '{
    userID:                 .userID,
    oauthAccount:           .oauthAccount,
    hasCompletedOnboarding: true
}' "$HOST_JSON")"

if ! printf '%s' "$extracted_json" | \
     jq -e '.userID and .oauthAccount' >/dev/null 2>&1; then
    warn "could not extract userID / oauthAccount from ${HOST_JSON} — skipping"
    exit 0
fi

# Take over the wizard state from the host (allowlist) — the wizard appears
# despite an existing login otherwise. Workspace-specific fields (projects,
# mcpServers) are deliberately not taken over.
if [[ "${CLAUDE_FORWARD_HOST_ONBOARDING:-true}" == "true" ]]; then
    extracted_json="$(printf '%s' "$extracted_json" | jq \
        --slurpfile host "$HOST_JSON" \
        '. + ($host[0] | {
            theme,
            firstStartTime,
            tipsHistory,
            editorMode,
            autoUpdates,
            verbose,
            previewFeaturesOptInList,
            subscriptionNoticeCount,
            bypassPermissionsModeAccepted,
            hasAvailableSubscription
        } | with_entries(select(.value != null)))')"
fi

# Option override for theme (wins over the host).
if [[ -n "${CLAUDE_THEME:-}" ]]; then
    extracted_json="$(printf '%s' "$extracted_json" | \
        jq --arg t "$CLAUDE_THEME" '.theme = $t')"
fi

# Merge into the existing file instead of replacing it: it already carries the
# workspace trust from above, and on a persistent home volume everything the
# user configured (projects, mcpServers, …). The fields from the host win.
extracted_json="$(read_json_or_empty "$TARGET_JSON" | \
    jq --slurpfile new <(printf '%s' "$extracted_json") '. + $new[0]')"

# Fallback for firstStartTime, the field Claude Code uses as wizard trigger:
# fill it with "now" if neither the host nor the existing file has it.
extracted_json="$(printf '%s' "$extracted_json" | jq '
    if .firstStartTime == null then .firstStartTime = (now * 1000 | floor) else . end
')"

# --- Install ---------------------------------------------------------------
# Harden TARGET_DIR once — install_for_target deliberately leaves parent
# directories untouched.
mkdir -p "$TARGET_DIR"
chmod 700 "$TARGET_DIR"
if [[ "$(id -u)" -eq 0 ]]; then
    chown "${TARGET_USER}:" "$TARGET_DIR"
fi

# install_for_target writes to a mktemp file in the target directory and
# renames it atomically. This way no symlinks are followed (which would be
# dangerous with a plain `cp` / shell redirect when running as root).
install_for_target "$HOST_CREDS" "$TARGET_CREDS" 600

tmp_json="$(mktemp)"
printf '%s\n' "$extracted_json" > "$tmp_json"
install_for_target "$tmp_json" "$TARGET_JSON" 600
rm -f "$tmp_json"

log "credentials and config installed for ${TARGET_USER}"

# --- Plugins + marketplaces (order: marketplaces first, then plugins) -----
# Both options are comma-separated strings (dev container Feature convention;
# native arrays are not supported). Items are trimmed; empty items are
# skipped.
#
# Note: this section only runs if the credential setup above did not leave
# with `exit 0` — which matches the requirement "after a successful login".
MARKETPLACES_CSV="${CLAUDE_MARKETPLACES:-}"
PLUGINS_CSV="${CLAUDE_PLUGINS:-}"

if [[ -n "$MARKETPLACES_CSV" ]] || [[ -n "$PLUGINS_CSV" ]]; then
    # Binary resolution: prefer the launcher created by `claude install`,
    # fall back to the bootstrap cache.
    CLAUDE_BIN="${TARGET_HOME}/.local/bin/claude"
    [[ -x "$CLAUDE_BIN" ]] || CLAUDE_BIN="/opt/claude-code/cache/claude"

    if [[ ! -x "$CLAUDE_BIN" ]]; then
        warn "no claude binary available — skipping plugin/marketplace setup"
    else
        # --- (1) Marketplaces first -----------------------------------------
        if [[ -n "$MARKETPLACES_CSV" ]]; then
            IFS=',' read -ra MARKETPLACES <<< "$MARKETPLACES_CSV"
            for mp in "${MARKETPLACES[@]}"; do
                mp="$(trim_ws "$mp")"
                [[ -z "$mp" ]] && continue
                log "adding marketplace: ${mp}"
                if ! run_as_target "$CLAUDE_BIN" plugin marketplace add "$mp"; then
                    warn "marketplace add failed for: ${mp}"
                fi
            done
        fi

        # --- (2) Plugins afterwards -----------------------------------------
        if [[ -n "$PLUGINS_CSV" ]]; then
            IFS=',' read -ra PLUGINS <<< "$PLUGINS_CSV"
            for plugin in "${PLUGINS[@]}"; do
                plugin="$(trim_ws "$plugin")"
                [[ -z "$plugin" ]] && continue
                log "installing plugin: ${plugin}"
                if ! run_as_target "$CLAUDE_BIN" plugin install "$plugin"; then
                    warn "plugin install failed for: ${plugin}"
                fi
            done
        fi
    fi
fi

