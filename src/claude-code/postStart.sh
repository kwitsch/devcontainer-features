#!/usr/bin/env bash
# postStart.sh — runs on every container start.
#
# Tasks:
#   (1) Refresh the credentials if the host has newer tokens
#       (criterion: claudeAiOauth.expiresAt strictly greater).
#   (2) On an account change on the host (different userID), merge the
#       account fields into the existing .claude.json — trust/dialog fields
#       are preserved.
#   (3) Workspace trust (per project) + remoteDialogSeen in .claude.json.
#   (4) settings.json: permissions.defaultMode, remoteControlAtStartup and
#       the matching skip* opt-in flags. Important: remoteControl AND the
#       auto-mode opt-out live in settings.json, NOT in .claude.json
#       (as of Claude Code >= 2.1.83).

set -euo pipefail

SCRIPT_TAG="claude-refresh"
. "$(dirname "$(readlink -f "$0")")/_lib.sh"

HOST_DIR="${HOST_CLAUDE_MOUNT:-/host_claude}"
HOST_CREDS="${HOST_DIR}/.claude/.credentials.json"
HOST_JSON="${HOST_DIR}/.claude.json"
HOST_SETTINGS="${HOST_DIR}/.claude/settings.json"

# --- Prerequisites --------------------------------------------------------
command -v jq >/dev/null 2>&1 || { warn "jq not found — skipping"; exit 0; }

resolve_target_paths

# Read a target-side JSON file, falling back to {} if missing or malformed.
# Prevents `set -euo pipefail` from killing the script on a corrupted
# .claude.json (manual edits, partial writes, etc.).
read_json_or_empty() {
    local f="$1"
    if [[ -f "$f" ]] && jq -e . "$f" >/dev/null 2>&1; then
        cat "$f"
    else
        printf '{}'
    fi
}

# Validate host credentials once; downstream steps gate on this flag rather
# than aborting the whole script — workspace trust and defaultMode below
# do not depend on credentials and should still run when none are mounted.
HOST_CREDS_OK=0
if [[ -r "$HOST_CREDS" ]] && \
   jq -e '.claudeAiOauth.accessToken and .claudeAiOauth.refreshToken' \
        "$HOST_CREDS" >/dev/null 2>&1; then
    HOST_CREDS_OK=1
else
    log "host credentials missing or malformed — skipping credential refresh"
fi

# --- (1) Credentials: copy if the host is strictly newer or none exist yet
if [[ "$HOST_CREDS_OK" == "1" ]]; then
    # `tonumber? // 0`: null/missing/string values fall back to 0 instead of
    # aborting the whole hook with a parse error under set -e.
    host_expires=$(jq -r '(.claudeAiOauth.expiresAt | tonumber? // 0)' "$HOST_CREDS")

    if [[ ! -f "$TARGET_CREDS" ]]; then
        log "no container credentials yet — installing from host"
        install_for_target "$HOST_CREDS" "$TARGET_CREDS" 600
    else
        container_expires=$(jq -r '(.claudeAiOauth.expiresAt | tonumber? // 0)' "$TARGET_CREDS" 2>/dev/null || echo 0)
        if [[ "$host_expires" -gt "$container_expires" ]]; then
            log "host credentials newer (${host_expires} > ${container_expires}) — refreshing"
            install_for_target "$HOST_CREDS" "$TARGET_CREDS" 600
        fi
    fi
fi

# --- (2) .claude.json: merge the account fields when the userID changed ---
#       (no replacement — trust/remote control fields would be lost)
FORWARD_HOST_ONBOARDING="${CLAUDE_FORWARD_HOST_ONBOARDING:-true}"
THEME_OPT="${CLAUDE_THEME:-}"

if [[ "$HOST_CREDS_OK" == "1" && -r "$HOST_JSON" ]] && \
   jq -e . "$HOST_JSON" >/dev/null 2>&1; then
    host_uid=$(jq -r '.userID // empty' "$HOST_JSON")
    container_uid=$(jq -r '.userID // empty' "$TARGET_JSON" 2>/dev/null || true)

    if [[ -n "$host_uid" && "$host_uid" != "$container_uid" ]]; then
        log "userID changed on host — merging account fields into .claude.json"
        current="$(read_json_or_empty "$TARGET_JSON")"
        merged="$(jq -n \
            --argjson cur "$current" \
            --slurpfile host "$HOST_JSON" \
            '$cur * {
                userID:                 $host[0].userID,
                oauthAccount:           $host[0].oauthAccount,
                hasCompletedOnboarding: true
            }')"
        tmp_file="$(mktemp)"
        printf '%s\n' "$merged" > "$tmp_file"
        install_for_target "$tmp_file" "$TARGET_JSON" 600
        rm -f "$tmp_file"
    fi
fi

# --- (2b) Add missing wizard state idempotently ---------------------------
#       Closes two gaps:
#         - older Feature versions did not write theme/firstStartTime
#           (re-run on a persistent volume).
#         - the host logged in again after container create (postCreate was
#           already done, and only the account fields were taken over).
#       Existing values are NOT overwritten (except by the theme option).
current="$(read_json_or_empty "$TARGET_JSON")"
desired_wizard="$current"

if [[ "$FORWARD_HOST_ONBOARDING" == "true" && -r "$HOST_JSON" ]] && \
   jq -e . "$HOST_JSON" >/dev/null 2>&1; then
    desired_wizard="$(printf '%s' "$desired_wizard" | jq \
        --slurpfile host "$HOST_JSON" \
        '($host[0] | {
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
        } | with_entries(select(.value != null))) as $h
         | $h * .')"
fi

# The theme option is an override (it wins over the host as well as over an
# existing value) — a value taken over from the host would stay otherwise,
# despite an explicit option value.
if [[ -n "$THEME_OPT" ]]; then
    desired_wizard="$(printf '%s' "$desired_wizard" | \
        jq --arg t "$THEME_OPT" '.theme = $t')"
fi

# Safety net: if theme is still empty after all of this (e.g. neither host
# nor option set it), default to "dark" — the picker is then guaranteed not
# to appear.
desired_wizard="$(printf '%s' "$desired_wizard" | jq '
    if (.theme // "") == "" then .theme = "dark" else . end
  | if .hasCompletedOnboarding != true then .hasCompletedOnboarding = true else . end
  | if .firstStartTime == null then .firstStartTime = (now * 1000 | floor) else . end
')"

if [[ "$(printf '%s' "$current"        | jq -S .)" != \
      "$(printf '%s' "$desired_wizard" | jq -S .)" ]]; then
    log "patching .claude.json wizard fields"
    tmp_file="$(mktemp)"
    printf '%s\n' "$desired_wizard" > "$tmp_file"
    install_for_target "$tmp_file" "$TARGET_JSON" 600
    rm -f "$tmp_file"
fi

# --- (3a) Workspace trust (idempotent re-apply — postCreate.sh already
#          sets it at container create; repeated here in case the workspace
#          changed between two starts).
apply_workspace_trust

# --- (3c) User CLAUDE.md (idempotent re-apply — postCreate already wrote it
#          at create time; this picks up changes of the host file. The diff
#          check inside the function skips the write if the computed content
#          is identical).
apply_user_claude_md

# --- (3b) remoteDialogSeen + remoteControlAtStartup migration in .claude.json
#         remoteDialogSeen:  top-level flag — only if remoteControl=true
#                            (the one-time Remote Control notice dialog
#                            appears otherwise).
REMOTE_CONTROL="${CLAUDE_REMOTE_CONTROL:-true}"
# The workspace path is needed in section (5) (remoteControlServer) below.
WORKSPACE="$(resolve_workspace_folder)"

current="$(read_json_or_empty "$TARGET_JSON")"
desired="$current"

if [[ "$REMOTE_CONTROL" == "true" ]]; then
    desired="$(printf '%s' "$desired" | jq '.remoteDialogSeen = true')"
fi
# Migration path: older Feature versions wrote remoteControlAtStartup here by
# mistake — remove it, otherwise the dead key stays in the file and causes
# confusion. The real value lives in settings.json.
desired="$(printf '%s' "$desired" | jq 'del(.remoteControlAtStartup)')"

if [[ "$(printf '%s' "$current"  | jq -S .)" != \
      "$(printf '%s' "$desired"  | jq -S .)" ]]; then
    log "patching .claude.json (remoteControl=${REMOTE_CONTROL})"
    tmp_file="$(mktemp)"
    printf '%s\n' "$desired" > "$tmp_file"
    install_for_target "$tmp_file" "$TARGET_JSON" 600
    rm -f "$tmp_file"
fi

# --- (4) settings.json: defaultMode + remoteControlAtStartup + skip flags
#       A real logged-in state shows: all three keys live here, NOT in
#       .claude.json. The skip* flags suppress the one-time opt-in dialogs
#       for auto/bypassPermissions.
DEFAULT_MODE="${CLAUDE_DEFAULT_MODE:-}"

cur_settings="$(read_json_or_empty "$TARGET_SETTINGS")"
new_settings="$cur_settings"

# Effective mode: the option is an override, otherwise the host value (if any).
#   Option set                -> option wins.
#   Option empty + host set   -> the host's permissions.defaultMode is used.
#   Option empty + host empty -> EFFECTIVE_MODE stays empty and settings.json
#                                is NOT touched below (no mirroring/deletion).
EFFECTIVE_MODE="$DEFAULT_MODE"
if [[ -z "$EFFECTIVE_MODE" && -r "$HOST_SETTINGS" ]] && \
   jq -e . "$HOST_SETTINGS" >/dev/null 2>&1; then
    EFFECTIVE_MODE="$(jq -r '.permissions.defaultMode // empty' "$HOST_SETTINGS" 2>/dev/null || true)"
fi

# defaultMode: only touch it if an effective mode was determined.
if [[ -n "$EFFECTIVE_MODE" ]]; then
    new_settings="$(printf '%s' "$new_settings" | jq --arg mode "$EFFECTIVE_MODE" '
        .permissions = ((.permissions // {}) | .defaultMode = $mode)
    ')"

    # Pre-accept the opt-in dialog of the respective mode.
    case "$EFFECTIVE_MODE" in
        auto)
            new_settings="$(printf '%s' "$new_settings" | jq '.skipAutoPermissionPrompt = true')"
            ;;
        bypassPermissions)
            new_settings="$(printf '%s' "$new_settings" | jq '.skipDangerousModePermissionPrompt = true')"
            ;;
    esac
fi

# remoteControlAtStartup: set or remove it idempotently
if [[ "$REMOTE_CONTROL" == "true" ]]; then
    new_settings="$(printf '%s' "$new_settings" | jq '.remoteControlAtStartup = true')"
else
    # Remove it explicitly — on persistent volumes the auto-registration would
    # otherwise survive an earlier remoteControl=true.
    new_settings="$(printf '%s' "$new_settings" | jq 'del(.remoteControlAtStartup)')"
fi

# statusLine: strict mirror of the host state.
#   useHostStatusbar=true + host has statusLine -> take over + link scripts
#   useHostStatusbar=true + host without one    -> remove
#   useHostStatusbar=false                      -> remove
USE_HOST_STATUSBAR="${CLAUDE_USE_HOST_STATUSBAR:-true}"
host_statusline=""
if [[ "$USE_HOST_STATUSBAR" == "true" && -r "$HOST_SETTINGS" ]] && \
   jq -e . "$HOST_SETTINGS" >/dev/null 2>&1; then
    host_statusline="$(jq -c '.statusLine // empty' "$HOST_SETTINGS" 2>/dev/null || true)"
fi

if [[ -n "$host_statusline" ]]; then
    # Link the referenced ~/.claude/ scripts from the host mount and localize
    # the command: absolute host-home paths (host user != container user) are
    # rewritten to the container path ${TARGET_DIR}/<rel>, so that the status
    # line resolves in the container. ~/ and $HOME/ stay verbatim.
    sl_command="$(printf '%s' "$host_statusline" | jq -r '.command // empty' 2>/dev/null || true)"
    localize_host_statusline_command "$sl_command"
    new_settings="$(printf '%s' "$new_settings" | \
        jq --argjson sl "$host_statusline" --arg cmd "$STATUSLINE_COMMAND_LOCALIZED" '
            .statusLine = ($sl + (if ($sl.command // null) != null
                                  then {command: $cmd} else {} end))
        ')"
else
    new_settings="$(printf '%s' "$new_settings" | jq 'del(.statusLine)')"
fi

if [[ "$(printf '%s' "$cur_settings" | jq -S .)" != \
      "$(printf '%s' "$new_settings" | jq -S .)" ]]; then
    log "patching ${TARGET_SETTINGS} (defaultMode=${EFFECTIVE_MODE:-<unchanged>}, remoteControl=${REMOTE_CONTROL}, useHostStatusbar=${USE_HOST_STATUSBAR})"
    tmp_file="$(mktemp)"
    printf '%s\n' "$new_settings" > "$tmp_file"
    install_for_target "$tmp_file" "$TARGET_SETTINGS" 600
    rm -f "$tmp_file"
fi

# --- (5) Optional: claude remote-control --spawn worktree as a daemon -----
#       (Feature option remoteControlServer = true)
START_RC_SERVER="${CLAUDE_REMOTE_CONTROL_SERVER:-false}"

if [[ "$START_RC_SERVER" == "true" ]]; then
    if [[ -z "$WORKSPACE" ]]; then
        warn "remoteControlServer requested but no workspace path known — skipping"
    elif [[ ! -e "$WORKSPACE/.git" ]]; then
        warn "remoteControlServer requested but ${WORKSPACE} is not a git repo (--spawn worktree requires git) — skipping"
    else
        PID_FILE="${TARGET_DIR}/remote-control.pid"
        LOG_FILE="${TARGET_DIR}/remote-control.log"

        # Idempotency: detect a daemon that is already running
        if [[ -r "$PID_FILE" ]] && kill -0 "$(cat "$PID_FILE" 2>/dev/null)" 2>/dev/null; then
            log "claude remote-control already running (pid $(cat "$PID_FILE")) — skipping spawn"
        else
            # Prefer the launcher created by `claude install`, else the cached binary
            CLAUDE_BIN="${TARGET_HOME}/.local/bin/claude"
            [[ -x "$CLAUDE_BIN" ]] || CLAUDE_BIN="/opt/claude-code/cache/claude"

            mkdir -p "$TARGET_DIR" 2>/dev/null || true

            log "spawning 'claude remote-control --spawn worktree' as ${TARGET_USER} (log: ${LOG_FILE})"
            if pid=$(run_as_target_background "$LOG_FILE" \
                        "$CLAUDE_BIN" remote-control --spawn worktree); then
                echo "$pid" > "$PID_FILE"
                if [[ "$(id -u)" -eq 0 ]]; then
                    chown "${TARGET_USER}:${TARGET_USER}" \
                        "$PID_FILE" "$LOG_FILE" 2>/dev/null || true
                fi
                log "remote-control daemon spawned (pid=${pid})"
            else
                warn "could not spawn as ${TARGET_USER} (need root, target-user, or passwordless sudo) — daemon not started"
            fi
        fi
    fi
fi
