#!/usr/bin/env bats
# Lifecycle scripts of claude-context-mode, on top of the claude-code library.

setup() {
    load helper
    setup_sandbox
    echo "v22.5.0" > "$SANDBOX/node-version"
    write_stub node "cat '$SANDBOX/node-version'"
    export CLAUDE_PLUGIN_LIST="$SANDBOX/plugins"
    : > "$CLAUDE_PLUGIN_LIST"
}

container_login() {
    echo '{"claudeAiOauth":{"accessToken":"a","refreshToken":"r"}}' > "$TEST_HOME/.claude/.credentials.json"
}

hook() { "$CONTEXT_MODE_DIR/$1.sh"; }

@test "nothing is installed without a login" {
    run hook postCreate
    [ "$status" -eq 0 ]
    [[ "$output" == *"not logged in"* ]]
    [ ! -s "$CLAUDE_CALLS" ]
}

@test "marketplace and plugin are installed after a login" {
    container_login
    echo "CTXMODE_MARKETPLACE=my/fork" > "$CONTEXT_MODE_DIR/config.env"
    hook postStart
    diff - "$CLAUDE_CALLS" <<'EOF'
plugin list
plugin marketplace add my/fork
plugin install context-mode@context-mode
EOF
}

@test "an installed plugin is not installed again, even with a long plugin list" {
    container_login
    # More than a pipe buffer after the match.
    { echo "context-mode@context-mode"; seq 1 100000; } > "$CLAUDE_PLUGIN_LIST"
    hook postStart
    [ "$(cat "$CLAUDE_CALLS")" = "plugin list" ]
}

@test "the node version check warns below 22.5 only" {
    container_login
    for version in v22.4.1 v20.19.0 unknown; do
        echo "$version" > "$SANDBOX/node-version"
        run hook postStart
        [ "$status" -eq 0 ]
        [[ "$output" == *WARN*22.5* ]]
    done
    for version in v22.5.0 v24.0.0 v23; do
        echo "$version" > "$SANDBOX/node-version"
        run hook postStart
        [[ "$output" != *WARN* ]]
    done
}

@test "a missing claude-code library is an error" {
    rm "$CLAUDE_CODE_DIR/_lib.sh"
    run hook postCreate
    [ "$status" -eq 1 ]
    [[ "$output" == *"claude-code dependency missing"* ]]
}
