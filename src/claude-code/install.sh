#!/usr/bin/env bash
# install.sh — Feature build-time hook (runs as root).
#
# Role: pre-warmed cache of the Claude Code binary at image build time.
#   - Downloads the current binary to /opt/claude-code/cache/claude
#   - Does NOT extend PATH (`claude install` in onCreate does that)
#   - Does NOT call `claude install` (it would land in root's home)
#
# onCreate.sh then calls
#       /opt/claude-code/cache/claude install <channel>
# as the target user — this bootstrap binary copies itself to
# ~/.local/share/claude/versions/<v>/ and creates the launcher at
# ~/.local/bin/claude (hardcoded, see anthropics/claude-code#21019).
#
# Download and verification logic is taken 1:1 from https://claude.ai/install.sh.

set -euo pipefail

FEATURE_DIR="/usr/local/share/claude-code"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

CC_CACHE_DIR="/opt/claude-code/cache"
CC_CACHE_BIN="${CC_CACHE_DIR}/claude"
CC_VERSION_FILE="${CC_CACHE_DIR}/VERSION"

# --- Helper: cross-distro package install ----------------------------------
pkg_install() {
    if   command -v apt-get  >/dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y
        apt-get install -y --no-install-recommends "$@"
        rm -rf /var/lib/apt/lists/*
    elif command -v apk      >/dev/null 2>&1; then apk add --no-cache "$@"
    elif command -v microdnf >/dev/null 2>&1; then microdnf install -y "$@" && microdnf clean all
    elif command -v dnf      >/dev/null 2>&1; then dnf install -y "$@" && dnf clean all
    elif command -v yum      >/dev/null 2>&1; then yum install -y "$@" && yum clean all
    else
        echo "ERROR: no supported package manager for: $*" >&2; exit 1
    fi
}

# --- (1) Tooling: jq, curl, ca-certificates, sudo (for postCreate) --------
need=()
command -v jq   >/dev/null 2>&1 || need+=("jq")
command -v curl >/dev/null 2>&1 || need+=("curl" "ca-certificates")
command -v sudo >/dev/null 2>&1 || need+=("sudo")
[[ ${#need[@]} -gt 0 ]] && pkg_install "${need[@]}"

# --- (2) Platform detection (1:1 from claude.ai/install.sh) ----------------
case "$(uname -s)" in
    Linux) ;;
    *) echo "ERROR: Feature only supports Linux containers (got $(uname -s))" >&2; exit 1 ;;
esac

case "$(uname -m)" in
    x86_64|amd64)  arch="x64"   ;;
    aarch64|arm64) arch="arm64" ;;
    *) echo "ERROR: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

if [ -f /lib/libc.musl-x86_64.so.1 ] \
   || [ -f /lib/libc.musl-aarch64.so.1 ] \
   || grep -q musl <<< "$(ldd /bin/ls 2>&1)"; then
    platform="linux-${arch}-musl"
else
    platform="linux-${arch}"
fi

# --- (3) Download + checksum -----------------------------------------------
# The bootstrap ALWAYS queries /latest (there is no /stable HTTP path); the
# channel choice `stable|latest` only matters for the `claude install` call
# in onCreate.
DOWNLOAD_BASE_URL="https://downloads.claude.ai/claude-code-releases"
TMP_DIR="$(mktemp -d -t claude-code.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Resolving latest Claude Code version..."
version="$(curl -fsSL "${DOWNLOAD_BASE_URL}/latest")"
[[ -n "$version" ]] || { echo "ERROR: empty version response from ${DOWNLOAD_BASE_URL}/latest" >&2; exit 1; }

echo "==> Fetching manifest for ${version}/${platform}..."
manifest="$(curl -fsSL "${DOWNLOAD_BASE_URL}/${version}/manifest.json")"
checksum="$(printf '%s' "$manifest" | jq -r ".platforms[\"${platform}\"].checksum // empty")"
[[ "$checksum" =~ ^[a-f0-9]{64}$ ]] \
    || { echo "ERROR: no valid checksum for platform ${platform} (version ${version})" >&2; exit 1; }

echo "==> Downloading binary..."
tmp_bin="${TMP_DIR}/claude"
curl -fsSL -o "$tmp_bin" "${DOWNLOAD_BASE_URL}/${version}/${platform}/claude"

actual="$(sha256sum "$tmp_bin" | cut -d' ' -f1)"
[[ "$actual" == "$checksum" ]] \
    || { echo "ERROR: checksum mismatch (expected $checksum, got $actual)" >&2; exit 1; }

# --- (4) Store the cache (world-read+exec, no PATH entry) -----------------
# Mode 0755: the target user must be able to run the cached binary (`claude
# install`). World-exec is fine because the cache only serves as the bootstrap
# source — the "productive" claude is the launcher that `claude install`
# creates at ~/.local/bin/claude.
install -d -m 0755 "$CC_CACHE_DIR"
install -m 0755 "$tmp_bin" "$CC_CACHE_BIN"
echo "$version" > "$CC_VERSION_FILE"
chmod 0644 "$CC_VERSION_FILE"
echo "==> Cached claude ${version} at ${CC_CACHE_BIN}"

# --- (5) Lifecycle scripts + library --------------------------------------
install -d -m 0755 "$FEATURE_DIR"
install -m 0644 "$SRC_DIR/_lib.sh"       "$FEATURE_DIR/_lib.sh"
install -m 0755 "$SRC_DIR/onCreate.sh"   "$FEATURE_DIR/onCreate.sh"
install -m 0755 "$SRC_DIR/postCreate.sh" "$FEATURE_DIR/postCreate.sh"
install -m 0755 "$SRC_DIR/postStart.sh"  "$FEATURE_DIR/postStart.sh"

# --- (6) Persist the options as runtime config ----------------------------
# Options are only available as env vars while install.sh runs; the lifecycle
# hooks (onCreate/postCreate/postStart) do not see them. The CLI does NOT
# substitute ${templateOption:...} in the containerEnv of a Feature manifest
# (that is Template syntax). The values are therefore persisted in a file
# that _lib.sh sources at its start.
CONFIG_ENV="${FEATURE_DIR}/config.env"
# Use ${VAR-default} (not ${VAR:-default}) so that an *explicit empty*
# user value — e.g. defaultMode="" — is preserved instead of being
# silently replaced by the install-time fallback.
{
    printf 'CLAUDE_TARGET_USER=%q\n'           "${TARGETUSER-}"
    printf 'CLAUDE_CHANNEL=%q\n'               "${CHANNEL-}"
    printf 'CLAUDE_DEFAULT_MODE=%q\n'          "${DEFAULTMODE-}"
    printf 'CLAUDE_REMOTE_CONTROL=%q\n'        "${REMOTECONTROL-true}"
    printf 'CLAUDE_REMOTE_CONTROL_SERVER=%q\n' "${REMOTECONTROLSERVER-false}"
    printf 'CLAUDE_MARKETPLACES=%q\n'          "${MARKETPLACES-}"
    printf 'CLAUDE_PLUGINS=%q\n'               "${PLUGINS-}"
    printf 'CLAUDE_FORWARD_HOST_ONBOARDING=%q\n' "${FORWARDHOSTONBOARDING-true}"
    printf 'CLAUDE_THEME=%q\n'                 "${THEME-}"
    printf 'CLAUDE_CLAUDEMD=%q\n'              "${CLAUDEMD-}"
    printf 'CLAUDE_HOST_CLAUDE_MERGE=%q\n'     "${HOSTCLAUDEMERGE-true}"
    printf 'CLAUDE_USE_HOST_STATUSBAR=%q\n'    "${USEHOSTSTATUSBAR-true}"
} > "$CONFIG_ENV"
chmod 0644 "$CONFIG_ENV"

echo "==> claude-code ${version} cached + claude-code installed."
