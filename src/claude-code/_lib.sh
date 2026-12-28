#!/usr/bin/env bash
# _lib.sh — shared helpers for the claude-code lifecycle scripts.
#
# Usage (in every script, *before* any other logic runs):
#     SCRIPT_TAG="claude-setup"
#     . "$(dirname "$(readlink -f "$0")")/_lib.sh"
#
# This script is sourced — do NOT execute it. It does *not* set
# `set -euo pipefail` itself; that is the responsibility of the caller.

# --- Logging ---------------------------------------------------------------
log()  { printf '[%s] %s\n'        "${SCRIPT_TAG:-claude}" "$*"; }
warn() { printf '[%s] WARN: %s\n'  "${SCRIPT_TAG:-claude}" "$*" >&2; }
fail() { printf '[%s] ERROR: %s\n' "${SCRIPT_TAG:-claude}" "$*" >&2; exit 1; }

# --- Load the runtime config ----------------------------------------------
# Option values cannot be substituted in the containerEnv of the Feature
# manifest (${templateOption:...} is Template syntax, not Feature syntax).
# install.sh therefore writes the values to a file that is sourced here,
# before any other logic, so that the CLAUDE_* variables are available to
# all functions below.
if [[ -f /usr/local/share/claude-code/config.env ]]; then
    # shellcheck disable=SC1091
    . /usr/local/share/claude-code/config.env
fi

# --- Target user detection -------------------------------------------------
# First non-root login-capable user from /etc/passwd (lowest UID >= 1000,
# < 65534, shell does not end in nologin|false). Echoes username or empty.
detect_target_user() {
    awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ \
             { print $3":"$1 }' /etc/passwd \
        | sort -n | head -n1 | cut -d: -f2
}

# Sets the global variables:
#   TARGET_USER, TARGET_HOME, TARGET_DIR, TARGET_CREDS, TARGET_JSON, TARGET_SETTINGS
# Resolution order: CLAUDE_TARGET_USER (override) -> auto-detection.
# Calls fail on errors.
# shellcheck disable=SC2034  # read by the sourcing scripts
resolve_target_paths() {
    TARGET_USER="${CLAUDE_TARGET_USER:-}"
    if [[ -z "$TARGET_USER" ]]; then
        TARGET_USER="$(detect_target_user)"
        [[ -n "$TARGET_USER" ]] || fail "no non-root login-capable user found in /etc/passwd"
        log "auto-detected target user: ${TARGET_USER}"
    fi
    id "$TARGET_USER" >/dev/null 2>&1 || fail "user '${TARGET_USER}' does not exist"

    TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
    [[ -n "$TARGET_HOME" && -d "$TARGET_HOME" ]] \
        || fail "could not resolve home for '${TARGET_USER}'"

    TARGET_DIR="${TARGET_HOME}/.claude"
    TARGET_CREDS="${TARGET_DIR}/.credentials.json"
    TARGET_JSON="${TARGET_HOME}/.claude.json"
    TARGET_SETTINGS="${TARGET_DIR}/settings.json"
}

# --- Run a command as TARGET_USER -----------------------------------------
# Usage: run_as_target /opt/claude-code/cache/claude install stable
# Strategies (in this order):
#   1. already TARGET_USER      -> direct call
#   2. as root                  -> `su - <user> -c <quoted-cmd>` (login shell)
#   3. with passwordless sudo   -> `sudo -iu <user> -- <cmd>`
#   4. otherwise                -> fail
run_as_target() {
    [[ -n "${TARGET_USER:-}" ]] || fail "run_as_target called before resolve_target_paths"

    if [[ "$(id -un)" == "$TARGET_USER" ]]; then
        "$@"
    elif [[ "$(id -u)" -eq 0 ]]; then
        # printf %q quotes every argv element shell-safely for su -c
        local quoted; quoted="$(printf ' %q' "$@")"
        su - "$TARGET_USER" -c "${quoted# }"
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        sudo -iu "$TARGET_USER" -- "$@"
    else
        fail "cannot run as ${TARGET_USER} — current user $(id -un), no passwordless sudo"
    fi
}

# --- Install a file atomically into a TARGET_USER path --------------------
# Writes to a mktemp file in the target directory, sets mode and owner, then
# renames it atomically. Deliberately does NOT touch the parent directory:
# postCreate.sh hardens ${TARGET_DIR} once, and paths outside of it (e.g.
# ~/.claude.json directly under $HOME) must not get a surprising chmod/chown.
# Usage: install_for_target <src> <dst> <mode>  (mode e.g. 600)
install_for_target() {
    local src="$1" dst="$2" mode="$3"
    [[ -n "${TARGET_USER:-}" ]] || fail "install_for_target called before resolve_target_paths"

    local dir; dir="$(dirname "$dst")"
    # If ${TARGET_DIR} is missing (e.g. postCreate soft-skipped because of
    # missing host credentials) and we run as root here, the directory must
    # belong to the target user — otherwise that user cannot write to it
    # later.
    if [[ ! -d "$dir" ]]; then
        mkdir -p "$dir"
        if [[ "$(id -u)" -eq 0 ]] && \
           [[ "$dir" == "${TARGET_DIR}" || "$dir" == "${TARGET_DIR}"/* ]]; then
            chmod 700 "$dir"
            chown "${TARGET_USER}:" "$dir"
        fi
    fi

    local tmp; tmp="$(mktemp -p "$dir" .stage.XXXXXX)"
    cp "$src" "$tmp"
    chmod "$mode" "$tmp"
    if [[ "$(id -u)" -eq 0 ]]; then
        chown "${TARGET_USER}:" "$tmp"
    fi
    mv "$tmp" "$dst"      # atomic (same file system)
}

# --- Read a JSON file of the target user ----------------------------------
# Falls back to {} if the file is missing or malformed. Prevents
# `set -euo pipefail` from killing a script on a corrupted .claude.json
# (manual edits, partial writes, etc.).
read_json_or_empty() {
    local f="$1"
    if [[ -f "$f" ]] && jq -e . "$f" >/dev/null 2>&1; then
        cat "$f"
    else
        printf '{}'
    fi
}

# --- Resolve the workspace folder -----------------------------------------
# Per dev container spec, lifecycle scripts run with cwd = workspaceFolder,
# so $PWD is the primary source. `containerEnv.${containerWorkspaceFolder}`
# is NOT substituted from a Feature manifest (Docker emits UndefinedVar and
# sets the variable to an empty/literal value), hence no lookup of a
# Feature-owned environment variable here.
#
# Sanity checks:
#   - absolute path that exists
#   - no literal "${...}" (leftover of a substitution)
#   - not /
#
# Echoes the resolved path, or nothing if no sensible one was found.
resolve_workspace_folder() {
    local cand
    for cand in "${1:-}" "${PWD:-}"; do
        [[ -z "$cand" ]] && continue
        [[ "$cand" == \$* ]] && continue
        [[ "$cand" == /* ]] || continue
        [[ "$cand" == "/" ]] && continue
        [[ -d "$cand" ]] || continue
        printf '%s' "$cand"
        return 0
    done

    # Last resort: /workspaces/<single-dir> — the default mount point in
    # VS Code / Codespaces dev containers.
    if [[ -d /workspaces ]]; then
        local found="" entry
        for entry in /workspaces/*/; do
            [[ -d "$entry" ]] || continue
            if [[ -n "$found" ]]; then
                # several candidates — do not guess
                printf ''
                return 0
            fi
            found="${entry%/}"
        done
        printf '%s' "$found"
    fi
}

# --- Apply workspace trust to all of /workspaces/* ------------------------
# Writes .projects[<subdir>] = { hasTrustDialogAccepted: true,
# hasCompletedProjectOnboarding: true } to TARGET_JSON for every immediate
# subdirectory of /workspaces. Idempotent.
#
# Called from both postCreate.sh and postStart.sh. At create time
# .claude.json may not exist yet (e.g. because host credentials are missing
# and postCreate exits early), so the function starts from an empty JSON
# object if necessary and creates the file itself.
#
# Precondition: resolve_target_paths was called before
# (TARGET_JSON / TARGET_USER must be set).
apply_workspace_trust() {
    if ! command -v jq >/dev/null 2>&1; then
        warn "jq not available — workspace-trust skipped"
        return 0
    fi
    if [[ -z "${TARGET_JSON:-}" ]]; then
        warn "TARGET_JSON not set — call resolve_target_paths first"
        return 0
    fi
    if [[ ! -d /workspaces ]]; then
        log "no /workspaces directory — workspace-trust skipped"
        return 0
    fi

    local trust_paths=() d
    for d in /workspaces/*/; do
        if [[ -d "$d" ]]; then trust_paths+=("${d%/}"); fi
    done

    if [[ ${#trust_paths[@]} -eq 0 ]]; then
        log "no /workspaces/*/ subdirs found — workspace-trust skipped"
        return 0
    fi

    local current desired
    current="$(read_json_or_empty "$TARGET_JSON")"
    desired="$current"

    local p
    for p in "${trust_paths[@]}"; do
        desired="$(printf '%s' "$desired" | jq --arg ws "$p" '
            .projects = ((.projects // {}) | .[$ws] = ((.[$ws] // {})
                | .hasTrustDialogAccepted        = true
                | .hasCompletedProjectOnboarding = true
            ))
        ')"
    done

    if [[ "$(printf '%s' "$current" | jq -S .)" != \
          "$(printf '%s' "$desired" | jq -S .)" ]]; then
        log "applying workspace-trust for: ${trust_paths[*]}"
        local tmp; tmp="$(mktemp)"
        printf '%s\n' "$desired" > "$tmp"
        install_for_target "$tmp" "$TARGET_JSON" 600
        rm -f "$tmp"
    fi
}

# --- Compose the user-level CLAUDE.md -------------------------------------
# Writes ${TARGET_DIR}/CLAUDE.md from two sources:
#   (1) CLAUDE_CLAUDEMD            — literal option content (if non-empty)
#   (2) ${HOST_DIR}/.claude/CLAUDE.md — if CLAUDE_HOST_CLAUDE_MERGE=true
#                                       and readable via the bind mount
# The option block and the host block are separated by one blank line.
#
# Both sources empty/absent → no-op (an existing container file is NOT
# touched).
#
# Idempotent: called from postCreate AND postStart; compares the computed
# body with the on-disk content and only writes on a difference.
#
# Precondition: resolve_target_paths was called before
# (TARGET_USER / TARGET_HOME / TARGET_DIR must be set).
# HOST_DIR is optionally taken from the caller's scope; the fallback is the
# default mount path (containerEnv sets HOST_CLAUDE_MOUNT).
apply_user_claude_md() {
    if [[ -z "${TARGET_DIR:-}" ]]; then
        warn "TARGET_DIR not set — call resolve_target_paths first"
        return 0
    fi

    local host_md="${HOST_DIR:-${HOST_CLAUDE_MOUNT:-/host_claude}}/.claude/CLAUDE.md"
    local opt="${CLAUDE_CLAUDEMD:-}"
    local merge="${CLAUDE_HOST_CLAUDE_MERGE:-true}"
    local body=""
    local used_host="no"

    if [[ -n "$opt" ]]; then
        body="$opt"
    fi

    if [[ "$merge" == "true" && -r "$host_md" ]]; then
        local host_content
        host_content="$(cat "$host_md")"
        if [[ -n "$body" ]]; then
            body="${body}"$'\n\n'"${host_content}"
        else
            body="$host_content"
        fi
        used_host="yes"
    fi

    # Normalize trailing newlines: the idempotency check below reads the file
    # via `$(cat …)`, which strips *all* trailing newlines. A claudeMd value (or
    # composed body) ending in "\n" would otherwise trigger a needless rewrite
    # on EVERY postStart, because the in-memory body keeps the newlines while
    # the on-disk variant loses them.
    while [[ "$body" == *$'\n' ]]; do body="${body%$'\n'}"; done

    if [[ -z "$body" ]]; then
        log "no CLAUDE.md content (option empty, host merge disabled or host file absent) — skipping"
        return 0
    fi

    local dst="${TARGET_DIR}/CLAUDE.md"

    # Idempotency: do not write if the on-disk content is identical.
    # `$(cat …)` strips trailing newlines and `printf '%s\n'` below writes
    # exactly one, so the comparison with the in-memory body matches.
    if [[ -f "$dst" ]] && [[ "$(cat "$dst")" == "$body" ]]; then
        log "${dst} up-to-date — skipping"
        return 0
    fi

    # Ensure and harden TARGET_DIR (idempotent — the credential install block
    # of postCreate does it again later anyway).
    mkdir -p "$TARGET_DIR"
    chmod 700 "$TARGET_DIR"
    if [[ "$(id -u)" -eq 0 ]]; then
        chown "${TARGET_USER}:" "$TARGET_DIR"
    fi

    local tmp; tmp="$(mktemp)"
    printf '%s\n' "$body" > "$tmp"
    install_for_target "$tmp" "$dst" 644
    rm -f "$tmp"

    local opt_marker
    if [[ -n "$opt" ]]; then opt_marker="yes"; else opt_marker="no"; fi
    log "wrote ${dst} (option=${opt_marker}, hostMerge=${used_host})"
}

# --- Resolve the release channel ------------------------------------------
# Precedence:
#   (1) Feature option CLAUDE_CHANNEL (if non-empty) — override
#   (2) Field `autoUpdatesChannel` of the host's `~/.claude/settings.json`
#       (Claude Code persists the choice of `claude install <channel>` there;
#        binary strings: "Saved autoUpdatesChannel= ... to user settings")
#   (3) Fallback "latest" — for Codespaces prebuilds (no host mount) or hosts
#       that have not set the value.
#
# Accepted values: "stable" | "latest". Any other value is discarded and
# falls through to the next step.
resolve_release_channel() {
    local override="${CLAUDE_CHANNEL:-}"
    case "$override" in
        stable|latest) printf '%s' "$override"; return ;;
    esac

    local host_settings="${HOST_CLAUDE_MOUNT:-/host_claude}/.claude/settings.json"
    if command -v jq >/dev/null 2>&1 && [[ -r "$host_settings" ]] && \
       jq -e . "$host_settings" >/dev/null 2>&1; then
        local val
        val="$(jq -r '.autoUpdatesChannel // empty' "$host_settings" 2>/dev/null || true)"
        case "$val" in
            stable|latest) printf '%s' "$val"; return ;;
        esac
    fi

    printf 'latest'
}

# Trim leading and trailing whitespace without external tools. Internal
# whitespace is preserved — important for paths with spaces in comma lists
# such as CLAUDE_MARKETPLACES / CLAUDE_PLUGINS.
trim_ws() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

# --- Background spawn as TARGET_USER --------------------------------------
# Starts a daemon process as TARGET_USER, detached from the parent (nohup +
# closed stdin + output redirect). Echoes the PID of the wrapper process;
# returns 0 on success, 1 if no way to spawn is available.
#
# Usage:
#   pid=$(run_as_target_background /path/to/log claude remote-control --spawn worktree)
#
# Depending on the path taken, the returned PID is:
#   - direct:  PID of the command itself
#   - su -c:   PID of the nohup wrapper (waits until su returns; `exec` in
#              the su -c string avoids an intermediate shell)
#   - sudo:    PID of the nohup wrapper (waits until sudo returns)
# In all cases the process lives exactly as long as the daemon.
run_as_target_background() {
    local logfile="$1"; shift
    [[ -n "${TARGET_USER:-}" ]] || fail "run_as_target_background called before resolve_target_paths"

    local pid
    if [[ "$(id -un)" == "$TARGET_USER" ]]; then
        nohup "$@" </dev/null >"$logfile" 2>&1 &
        pid=$!
        disown
    elif [[ "$(id -u)" -eq 0 ]]; then
        local quoted; quoted="$(printf ' %q' "$@")"
        nohup su - "$TARGET_USER" -c "exec${quoted}" \
            </dev/null >"$logfile" 2>&1 &
        pid=$!
        disown
    elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
        nohup sudo -iu "$TARGET_USER" -- "$@" \
            </dev/null >"$logfile" 2>&1 &
        pid=$!
        disown
    else
        return 1
    fi
    echo "$pid"
}

# --- Detect a running remote-control daemon -------------------------------
# True (0) if the PID from the given PID file belongs to a remote-control
# process. The PID alone is not enough: the file survives a container restart,
# after which PIDs are assigned again from the start, so the number usually
# belongs to an unrelated process.
remote_control_running() {
    local pid_file="$1" pid=""
    [[ -r "$pid_file" ]] || return 1
    read -r pid < "$pid_file" || true
    [[ "$pid" =~ ^[0-9]+$ && -r "/proc/${pid}/cmdline" ]] || return 1
    [[ "$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null)" == *remote-control* ]]
}

# --- statusLine: link host scripts + localize the command ------------------
# The host's statusLine command refers to its script via the host home — as
# ~/.claude/<rel>, $HOME/.claude/<rel> OR as an absolute host-home path
# /home/<hostuser>/.claude/<rel> (the form Claude Code's /statusline writes
# by default). The container user is a different one (different $HOME), so an
# absolute host path points nowhere inside the container. This function:
#   (1) creates a symlink ${TARGET_DIR}/<rel> -> ${HOST_CLAUDE_MOUNT}/.claude/<rel>
#       for every referenced .claude/<rel> script, and
#   (2) rewrites absolute host-home tokens in the command to the container
#       path — by replacing the home PREFIX (/home/<hostuser>/.claude/ ->
#       ${TARGET_DIR}/), so that overlapping/nested paths stay consistent
#       instead of being cut apart as substrings. ~/ and $HOME/ stay verbatim
#       (they resolve in the container via shell expansion + symlink).
#
# The (possibly rewritten) result is stored in the global variable
# STATUSLINE_COMMAND_LOCALIZED. Tokens whose source does not exist in the host
# mount stay untouched (no symlink, no prefix rewrite) — the command is still
# mirrored, and a note is logged. A *regular* file that already exists at the
# symlink target is NOT overwritten.
#
# Only whitespace-separated words that ARE a .claude/<rel> path AS A WHOLE
# are recognized (all three spellings). This keeps the function out of URLs
# (https://x/.claude/y), VAR=/a:/b/.claude/c and the like; npx calls and
# inline snippets without a .claude reference stay unchanged.
#
# Precondition: resolve_target_paths was called (TARGET_DIR/TARGET_USER).
# shellcheck disable=SC2034  # STATUSLINE_COMMAND_LOCALIZED is read by the caller
localize_host_statusline_command() {
    local command_str="$1"
    STATUSLINE_COMMAND_LOCALIZED="$command_str"
    [[ -n "$command_str" ]] || return 0
    [[ -n "${TARGET_DIR:-}" ]] || { warn "localize_host_statusline_command: TARGET_DIR not set"; return 0; }

    local host_dir="${HOST_CLAUDE_MOUNT:-/host_claude}/.claude"
    local result="$command_str"
    # A word is a candidate only if it completely has the form
    # (~|$HOME|/abs)/.claude/<rel> — anchored with ^…$ over the word.
    # shellcheck disable=SC2016  # the literal text $HOME is matched
    local re='^(~|\$HOME|/[^[:space:]]*)/\.claude/[^[:space:]]+$'
    local word rel src dst dstdir host_prefix
    local -a words=()
    read -ra words <<< "$command_str"
    for word in "${words[@]}"; do
        [[ "$word" =~ $re ]] || continue
        rel="${word#*/.claude/}"

        src="${host_dir}/${rel}"
        dst="${TARGET_DIR}/${rel}"

        if [[ ! -e "$src" ]]; then
            log "statusLine references ${word} but ${src} not in host mount — leaving verbatim"
            continue
        fi
        if [[ -e "$dst" && ! -L "$dst" ]]; then
            warn "refusing to overwrite regular file ${dst} with statusLine symlink — leaving token verbatim"
            continue
        fi

        dstdir="$(dirname "$dst")"
        if [[ ! -d "$dstdir" ]]; then
            mkdir -p "$dstdir"
            if [[ "$(id -u)" -eq 0 ]]; then
                chown "${TARGET_USER}:" "$dstdir" 2>/dev/null || true
            fi
        fi

        log "linking statusLine script ${dst} -> ${src}"
        run_as_target ln -sfn "$src" "$dst"

        # Rewrite absolute host-home paths only. The home prefix (everything
        # before rel, up to and including /.claude/) is consistently replaced
        # by ${TARGET_DIR}/ — derived from rel, so that it matches the symlink
        # target ${TARGET_DIR}/${rel} exactly. ~/ and $HOME/ already resolve
        # correctly and stay unchanged.
        if [[ "$word" == /* ]]; then
            host_prefix="${word%"$rel"}"
            result="${result//"$host_prefix"/"${TARGET_DIR}/"}"
        fi
    done

    STATUSLINE_COMMAND_LOCALIZED="$result"
}
