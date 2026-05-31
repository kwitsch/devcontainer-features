#!/usr/bin/env bash
# install.sh — Feature build-time hook (runs as root).
#
# Role: install the context-mode sandbox language runtimes that have NO
# official devcontainer Feature (Perl, R, Elixir, Bun), each behind a
# default-on toggle, and stage the lifecycle scripts + a config.env that the
# lifecycle hooks source. node/python/ruby/go/rust/php/dotnet are pulled in via
# the manifest's dependsOn and are NOT handled here.
#
# Runtime-install failures are non-fatal (warn-and-continue): a missing runtime
# only makes that language unavailable in the sandbox; the rest still works.

set -euo pipefail

FEATURE_DIR="/usr/local/share/claude-context-mode"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

# Options arrive as UPPERCASE env vars. ${VAR-default} (not ${VAR:-default})
# preserves an explicit empty value where that matters.
INSTALL_PERL="${INSTALLPERL-true}"
INSTALL_R="${INSTALLR-true}"
INSTALL_ELIXIR="${INSTALLELIXIR-true}"
INSTALL_BUN="${INSTALLBUN-true}"

log()  { printf '[claude-context-mode] %s\n'       "$*"; }
warn() { printf '[claude-context-mode] WARN: %s\n' "$*" >&2; }

# apt-based soft installer: warn-and-continue on any failure.
apt_soft_install() {
    if ! command -v apt-get >/dev/null 2>&1; then
        warn "apt-get not available — cannot install: $* (skipping)"
        return 0
    fi
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y || warn "apt-get update failed (continuing)"
    if apt-get install -y --no-install-recommends "$@"; then
        rm -rf /var/lib/apt/lists/*
    else
        warn "failed to install: $* (continuing without it)"
        rm -rf /var/lib/apt/lists/* || true
    fi
    return 0
}

# --- (1) Perl --------------------------------------------------------------
if [[ "$INSTALL_PERL" == "true" ]]; then
    if command -v perl >/dev/null 2>&1; then
        log "perl already present — skipping"
    else
        log "installing perl"
        apt_soft_install perl
    fi
fi

# --- (2) R -----------------------------------------------------------------
if [[ "$INSTALL_R" == "true" ]]; then
    if command -v R >/dev/null 2>&1; then
        log "R already present — skipping"
    else
        log "installing R (r-base)"
        apt_soft_install r-base
    fi
fi

# --- (3) Elixir ------------------------------------------------------------
if [[ "$INSTALL_ELIXIR" == "true" ]]; then
    if command -v elixir >/dev/null 2>&1; then
        log "elixir already present — skipping"
    else
        log "installing elixir (pulls erlang)"
        apt_soft_install elixir
    fi
fi

# --- (4) Bun ---------------------------------------------------------------
# Installed system-wide (BUN_INSTALL=/usr/local -> /usr/local/bin/bun) so any
# target user resolves it on PATH. The installer needs curl + unzip.
if [[ "$INSTALL_BUN" == "true" ]]; then
    if command -v bun >/dev/null 2>&1 || [[ -x /usr/local/bin/bun ]]; then
        log "bun already present — skipping"
    elif ! command -v curl >/dev/null 2>&1; then
        warn "curl not available — cannot install bun (skipping)"
    else
        command -v unzip >/dev/null 2>&1 || apt_soft_install unzip
        log "installing bun (official installer) to /usr/local"
        if curl -fsSL https://bun.sh/install | BUN_INSTALL=/usr/local bash; then
            log "bun installed at /usr/local/bin/bun"
        else
            warn "bun install failed (continuing without it)"
        fi
    fi
fi

# --- (5) Stage lifecycle scripts + shared lib -----------------------------
install -d -m 0755 "$FEATURE_DIR"
install -m 0644 "$SRC_DIR/_lib_ctxmode.sh" "$FEATURE_DIR/_lib_ctxmode.sh"
install -m 0755 "$SRC_DIR/postCreate.sh"   "$FEATURE_DIR/postCreate.sh"
install -m 0755 "$SRC_DIR/postStart.sh"    "$FEATURE_DIR/postStart.sh"

# --- (6) Persist options for the lifecycle hooks --------------------------
# Options are only visible to install.sh; the lifecycle hooks read them from
# here. CLAUDE_TARGET_USER is named to match claude-code's resolve_target_paths
# (we reuse that function); it is sourced AFTER claude-code's _lib.sh so our
# value wins.
CONFIG_ENV="${FEATURE_DIR}/config.env"
{
    # Only override CLAUDE_TARGET_USER when our option is set explicitly — an
    # empty value would clobber a targetUser that the claude-code Feature set
    # (our config.env is sourced after claude-code's), routing the plugin
    # install to the wrong, credential-less user.
    [[ -n "${TARGETUSER-}" ]] && printf 'CLAUDE_TARGET_USER=%q\n' "$TARGETUSER" || true
    printf 'CTXMODE_MARKETPLACE=%q\n' "${MARKETPLACE-mksglu/context-mode}"
} > "$CONFIG_ENV"
chmod 0644 "$CONFIG_ENV"

log "staged lifecycle scripts + config.env at ${FEATURE_DIR}"
