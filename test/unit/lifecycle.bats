#!/usr/bin/env bats
# onCreate.sh, postCreate.sh and postStart.sh of claude-code as whole scripts.

setup() {
    load helper
    setup_sandbox
    JSON="$TEST_HOME/.claude.json"
    SETTINGS="$TEST_HOME/.claude/settings.json"
    CREDS="$TEST_HOME/.claude/.credentials.json"
    PID_FILE="$TEST_HOME/.claude/remote-control.pid"
    BYSTANDER=""
}

teardown() {
    if [ -n "$BYSTANDER" ]; then kill "$BYSTANDER" 2>/dev/null || true; fi
    # Only the daemon of this sandbox: its command line names the sandbox.
    if [ -r "$PID_FILE" ] && grep -q "$SANDBOX" "/proc/$(cat "$PID_FILE")/cmdline" 2>/dev/null; then
        kill "$(cat "$PID_FILE")"
    fi
}

@test "onCreate installs the resolved channel once" {
    echo '{"autoUpdatesChannel":"stable"}' > "$HOST_DIR/.claude/settings.json"
    "$CLAUDE_CODE_DIR/onCreate.sh"
    [ "$(cat "$CLAUDE_CALLS")" = "install stable" ]

    install -D "$SANDBOX/opt/claude-code/cache/claude" "$TEST_HOME/.local/bin/claude"
    "$CLAUDE_CODE_DIR/onCreate.sh"
    [ "$(wc -l < "$CLAUDE_CALLS")" -eq 1 ]
}

@test "postCreate without a host login applies trust and CLAUDE.md only" {
    CLAUDE_CLAUDEMD="from option" CLAUDE_PLUGINS="a@b" post_create
    json "$JSON" '(.projects | length) == 1 and .userID == null'
    [ "$(cat "$TEST_HOME/.claude/CLAUDE.md")" = "from option" ]
    [ ! -e "$CREDS" ]
    [ ! -s "$CLAUDE_CALLS" ]
}

@test "postCreate forwards login and wizard state, not the host's projects" {
    host_login
    post_create
    cmp "$CREDS" "$HOST_DIR/.claude/.credentials.json"
    [ "$(stat -c %a "$CREDS")" = "600" ]
    json "$JSON" '.userID == "host-user" and .hasCompletedOnboarding and .theme == "light"'
    json "$JSON" '.firstStartTime > 0 and (.projects | has("/host/only") | not)'
}

@test "postCreate keeps the workspace trust and the existing configuration" {
    host_login
    echo '{"mcpServers":{"mine":{}},"theme":"dark"}' > "$JSON"
    post_create
    json "$JSON" '.projects[].hasTrustDialogAccepted == true'
    json "$JSON" '.mcpServers | has("mine")'
    json "$JSON" '.theme == "light"'
}

@test "postCreate skips a malformed host .claude.json" {
    host_login
    echo '{"userID":' > "$HOST_DIR/.claude.json"
    run post_create
    [ "$status" -eq 0 ]
    [[ "$output" == *"not valid JSON"* ]]
}

@test "postCreate adds marketplaces before plugins and trims the lists" {
    host_login
    CLAUDE_MARKETPLACES=" org/one , ,org/two" CLAUDE_PLUGINS="p@one , " post_create
    diff - "$CLAUDE_CALLS" <<'EOF'
plugin marketplace add org/one
plugin marketplace add org/two
plugin install p@one
EOF
}

@test "CLAUDE.md combines option and host content" {
    printf 'host\n' > "$HOST_DIR/.claude/CLAUDE.md"
    CLAUDE_CLAUDEMD="option" post_create
    [ "$(cat "$TEST_HOME/.claude/CLAUDE.md")" = $'option\n\nhost' ]
    CLAUDE_HOST_CLAUDE_MERGE=false CLAUDE_CLAUDEMD=$'only\n\n' post_create
    [ "$(cat "$TEST_HOME/.claude/CLAUDE.md")" = "only" ]
    CLAUDE_HOST_CLAUDE_MERGE=false CLAUDE_CLAUDEMD=$'only\n\n' run post_start
    [[ "$output" == *"CLAUDE.md up-to-date"* ]]
}

@test "postStart refreshes the credentials only from a newer host token" {
    host_login 2000
    echo '{"claudeAiOauth":{"accessToken":"c","refreshToken":"c","expiresAt":3000}}' > "$CREDS"
    post_start
    json "$CREDS" '.claudeAiOauth.accessToken == "c"'
    host_login 4000
    post_start
    json "$CREDS" '.claudeAiOauth.accessToken == "a"'
}

@test "postStart takes over a new account completely and keeps the rest" {
    host_login
    echo '{"userID":"old","oauthAccount":{"organizationName":"old org"},"mcpServers":{"mine":{}}}' > "$JSON"
    post_start
    json "$JSON" '.userID == "host-user" and .oauthAccount == {"emailAddress":"host@example.com"}'
    json "$JSON" '.mcpServers | has("mine")'
}

@test "postStart merges a new account into a large .claude.json" {
    host_login
    # Above the kernel limit for a single argument: 128 KiB with 4 KiB pages,
    # 512 KiB with 16 KiB pages.
    jq -n '{userID: "old", filler: ("x" * 600000)}' > "$JSON"
    post_start
    json "$JSON" '.userID == "host-user" and (.filler | length) == 600000'
}

@test "postStart keeps the container's wizard state, the theme option wins" {
    host_login
    echo '{"userID":"host-user","theme":"dark-ansi"}' > "$JSON"
    post_start
    json "$JSON" '.theme == "dark-ansi"'
    CLAUDE_THEME=light-ansi post_start
    json "$JSON" '.theme == "light-ansi"'
}

@test "postStart recovers from malformed container files" {
    echo '{' > "$JSON"
    echo '{' > "$SETTINGS"
    post_start
    json "$JSON" '.theme == "dark" and .remoteDialogSeen'
    json "$SETTINGS" '.remoteControlAtStartup == true'
}

@test "postStart does not fail without a workspace" {
    rmdir "$WORKSPACES/project"
    cd /
    post_start
    json "$SETTINGS" '.remoteControlAtStartup == true'
}

@test "settings.json: option wins over the host mode, unrelated keys stay" {
    echo '{"permissions":{"defaultMode":"auto"}}' > "$HOST_DIR/.claude/settings.json"
    echo '{"permissions":{"allow":["Read"]},"model":"x"}' > "$SETTINGS"
    post_start
    json "$SETTINGS" '.permissions == {"allow":["Read"],"defaultMode":"auto"} and .skipAutoPermissionPrompt and .model == "x"'
    CLAUDE_DEFAULT_MODE=plan post_start
    json "$SETTINGS" '.permissions.defaultMode == "plan"'
}

@test "remoteControl=false removes the key and sets no dialog flag" {
    echo '{"remoteControlAtStartup":true}' > "$SETTINGS"
    echo '{"remoteControlAtStartup":true}' > "$JSON"
    CLAUDE_REMOTE_CONTROL=false post_start
    json "$SETTINGS" 'has("remoteControlAtStartup") | not'
    json "$JSON" '(has("remoteControlAtStartup") or has("remoteDialogSeen")) | not'
}

@test "statusLine mirrors the host strictly" {
    touch "$HOST_DIR/.claude/line.sh"
    echo '{"statusLine":{"type":"command","command":"bash /home/other/.claude/line.sh"}}' \
        > "$HOST_DIR/.claude/settings.json"
    post_start
    json "$SETTINGS" ".statusLine.command == \"bash $TEST_HOME/.claude/line.sh\""
    [ "$(readlink "$TEST_HOME/.claude/line.sh")" = "$HOST_DIR/.claude/line.sh" ]
    CLAUDE_USE_HOST_STATUSBAR=false post_start
    json "$SETTINGS" 'has("statusLine") | not'
}

@test "a second postStart changes nothing" {
    host_login
    post_create
    post_start
    before="$(stat -c '%i %n' "$JSON" "$SETTINGS" "$CREDS")"
    post_start
    [ "$(stat -c '%i %n' "$JSON" "$SETTINGS" "$CREDS")" = "$before" ]
}

@test "remoteControlServer needs a git repository" {
    CLAUDE_REMOTE_CONTROL_SERVER=true run post_start
    [ "$status" -eq 0 ]
    [[ "$output" == *"is not a git repo"* ]]
    [ ! -e "$PID_FILE" ]
}

@test "remoteControlServer starts one daemon" {
    mkdir .git
    CLAUDE_REMOTE_CONTROL_SERVER=true post_start
    pid="$(cat "$PID_FILE")"
    kill -0 "$pid"
    CLAUDE_REMOTE_CONTROL_SERVER=true run post_start
    [[ "$output" == *"already running"* ]]
    [ "$(cat "$PID_FILE")" = "$pid" ]
}

@test "remoteControlServer ignores a stale PID that belongs to another process" {
    mkdir .git
    sleep 60 3>&- &
    BYSTANDER=$!
    echo "$BYSTANDER" > "$PID_FILE"
    CLAUDE_REMOTE_CONTROL_SERVER=true post_start
    [ "$(cat "$PID_FILE")" != "$BYSTANDER" ]
    kill -0 "$(cat "$PID_FILE")"
}
