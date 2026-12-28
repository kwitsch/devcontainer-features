#!/usr/bin/env bats
# Helpers of src/claude-code/_lib.sh.

setup() {
    load helper
    setup_sandbox
    # shellcheck source=src/claude-code/_lib.sh
    . "$CLAUDE_CODE_DIR/_lib.sh"
}

@test "detect_target_user takes the lowest login-capable UID from 1000" {
    cat > "$SANDBOX/passwd" <<'EOF'
root:x:0:0::/root:/bin/bash
service:x:999:999::/srv:/bin/bash
nologin:x:1000:1000::/home/nologin:/usr/sbin/nologin
disabled:x:1001:1001::/home/disabled:/bin/false
second:x:1003:1003::/home/second:/bin/bash
first:x:1002:1002::/home/first:/bin/zsh
nobody:x:65534:65534::/:/bin/sh
EOF
    [ "$(detect_target_user)" = "first" ]
}

@test "resolve_target_paths fails without a login-capable user" {
    echo 'root:x:0:0::/root:/bin/bash' > "$SANDBOX/passwd"
    run resolve_target_paths
    [ "$status" -eq 1 ]
    [[ "$output" == *"no non-root login-capable user"* ]]
}

@test "resolve_target_paths fails for an unknown targetUser" {
    CLAUDE_TARGET_USER="no-such-user-here" run resolve_target_paths
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not exist"* ]]
}

@test "trim_ws removes outer whitespace only" {
    [ "$(trim_ws $'  \ta b\t ')" = "a b" ]
    [ "$(trim_ws '   ')" = "" ]
}

@test "resolve_release_channel: option, then host, then latest" {
    [ "$(resolve_release_channel)" = "latest" ]
    echo '{"autoUpdatesChannel":"stable"}' > "$HOST_DIR/.claude/settings.json"
    [ "$(resolve_release_channel)" = "stable" ]
    [ "$(CLAUDE_CHANNEL=latest resolve_release_channel)" = "latest" ]
    [ "$(CLAUDE_CHANNEL=bogus resolve_release_channel)" = "stable" ]
    echo '{"autoUpdatesChannel":"bogus"}' > "$HOST_DIR/.claude/settings.json"
    [ "$(resolve_release_channel)" = "latest" ]
}

@test "resolve_workspace_folder prefers the working directory" {
    [ "$(resolve_workspace_folder)" = "$WORKSPACES/project" ]
}

@test "resolve_workspace_folder falls back to the only workspace" {
    cd /
    [ "$(resolve_workspace_folder)" = "$WORKSPACES/project" ]
    mkdir "$WORKSPACES/other"
    [ "$(resolve_workspace_folder)" = "" ]
}

@test "resolve_workspace_folder succeeds without any workspace" {
    cd /
    rmdir "$WORKSPACES/project"
    run resolve_workspace_folder
    [ "$status" -eq 0 ]
    [ "$output" = "" ]
}

@test "install_for_target replaces a symlink instead of following it" {
    resolve_target_paths
    echo victim > "$SANDBOX/victim"
    ln -s "$SANDBOX/victim" "$TARGET_CREDS"
    echo new > "$SANDBOX/new"
    install_for_target "$SANDBOX/new" "$TARGET_CREDS" 600
    [ "$(cat "$SANDBOX/victim")" = "victim" ]
    [ ! -L "$TARGET_CREDS" ]
    [ "$(stat -c %a "$TARGET_CREDS")" = "600" ]
}

@test "files get the login group of the user, not a group of the same name" {
    write_stub id "[ \"\$1\" = -u ] && echo 0 || $(command -v id) \"\$@\""
    write_stub chown "echo \"\$1\" >> '$SANDBOX/chown.calls'"
    resolve_target_paths
    echo new > "$SANDBOX/new"
    install_for_target "$SANDBOX/new" "$TARGET_CREDS" 600
    [ "$(cat "$SANDBOX/chown.calls")" = "${TEST_USER}:" ]
}

@test "remote_control_running rejects missing, invalid and dead PIDs" {
    run remote_control_running "$SANDBOX/none"
    [ "$status" -eq 1 ]
    echo garbage > "$SANDBOX/pid"
    run remote_control_running "$SANDBOX/pid"
    [ "$status" -eq 1 ]
    echo 999999999 > "$SANDBOX/pid"
    run remote_control_running "$SANDBOX/pid"
    [ "$status" -eq 1 ]
}
