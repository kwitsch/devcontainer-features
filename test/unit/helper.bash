# Shared sandbox for the bats tests.
#
# The lifecycle scripts write to the target user's home and use fixed paths of
# the container. setup_sandbox copies them with every such path redirected below
# $SANDBOX and replaces `getent`, so that the target user (the current user, no
# privileges needed) gets a home inside the sandbox. The real home is never used.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

setup_sandbox() {
    SANDBOX="$(mktemp -d "${BATS_TEST_TMPDIR}/sandbox.XXXXXX")"
    TEST_USER="$(id -un)"
    TEST_HOME="${SANDBOX}/home"
    HOST_DIR="${SANDBOX}/host_claude"
    WORKSPACES="${SANDBOX}/workspaces"
    CLAUDE_CODE_DIR="${SANDBOX}/share/claude-code"
    CONTEXT_MODE_DIR="${SANDBOX}/share/claude-context-mode"
    CLAUDE_CALLS="${SANDBOX}/claude.calls"
    export CLAUDE_CALLS
    mkdir -p "$TEST_HOME/.claude" "$HOST_DIR/.claude" "$WORKSPACES/project" \
        "$SANDBOX/bin" "$SANDBOX/opt/claude-code/cache" "$CLAUDE_CODE_DIR" "$CONTEXT_MODE_DIR"
    : > "$CLAUDE_CALLS"

    local script
    for script in "$REPO_ROOT"/src/claude-code/*.sh; do
        stage "$script" "$CLAUDE_CODE_DIR"
    done
    for script in "$REPO_ROOT"/src/claude-context-mode/*.sh; do
        stage "$script" "$CONTEXT_MODE_DIR"
    done

    printf '%s:x:1000:1000::%s:/bin/bash\n' "$TEST_USER" "$TEST_HOME" > "$SANDBOX/passwd"
    write_stub getent "grep \"^\$2:\" '$SANDBOX/passwd'"

    cat > "$SANDBOX/opt/claude-code/cache/claude" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CLAUDE_CALLS"
case "$*" in
    "plugin list") cat "${CLAUDE_PLUGIN_LIST:-/dev/null}" ;;
    remote-control*) trap 'kill $!' TERM; sleep 60 & wait ;;
esac
STUB
    chmod +x "$SANDBOX/opt/claude-code/cache/claude"

    export HOME="$TEST_HOME" HOST_CLAUDE_MOUNT="$HOST_DIR" PATH="$SANDBOX/bin:$PATH"
    [ "$(getent passwd "$TEST_USER" | cut -d: -f6)" = "$TEST_HOME" ] || {
        echo "sandbox is not active, refusing to run" >&2
        return 1
    }
    cd "$WORKSPACES/project" || return 1
}

# Copy a script and redirect the fixed container paths into the sandbox.
stage() {
    sed -e "s#/usr/local/share/#${SANDBOX}/share/#g" \
        -e "s#/opt/claude-code#${SANDBOX}/opt/claude-code#g" \
        -e "s#/workspaces#${WORKSPACES}#g" \
        -e "s#/etc/passwd#${SANDBOX}/passwd#g" \
        "$1" > "$2/$(basename "$1")"
    chmod +x "$2/$(basename "$1")"
}

write_stub() {
    printf '#!/usr/bin/env bash\n%s\n' "$2" > "$SANDBOX/bin/$1"
    chmod +x "$SANDBOX/bin/$1"
}

# Host login: credentials (expiresAt = $1, default 2000) and the account file.
host_login() {
    printf '{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":%s}}' \
        "${1:-2000}" > "$HOST_DIR/.claude/.credentials.json"
    printf '{"userID":"host-user","oauthAccount":{"emailAddress":"host@example.com"},"theme":"light","projects":{"/host/only":{}}}' \
        > "$HOST_DIR/.claude.json"
}

post_create() { "$CLAUDE_CODE_DIR/postCreate.sh"; }
# bats waits for everything that holds fd 3, so the daemon must not inherit it.
post_start() { "$CLAUDE_CODE_DIR/postStart.sh" 3>&-; }

# Assert that a jq expression is true for a file.
json() {
    jq -e "$2" "$1" > /dev/null || {
        printf 'not true: %s\n' "$2" >&2
        cat "$1" >&2
        return 1
    }
}
