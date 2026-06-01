#!/bin/bash
# Scenario: defaultMode="" (host mirror), remoteControl=false,
# remoteControlServer=false, useHostStatusbar=false
# Verifies that .claude.json gets only workspace trust (no remoteDialogSeen),
# and that with defaultMode="" the host's permissions.defaultMode is mirrored
# into settings.json — the CI host stub sets "auto", so settings.json must carry
# defaultMode="auto" plus the skipAutoPermissionPrompt opt-in flag. remoteControl
# stays off (no remoteControlAtStartup) and with useHostStatusbar=false the host's
# statusLine is NOT mirrored into settings.json.

set -e
source dev-container-features-test-lib

TARGET_USER="$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false)$/ \
    { print $3":"$1 }' /etc/passwd | sort -n | head -n1 | cut -d: -f2)"
check "target user resolved" test -n "$TARGET_USER"

TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

# defaultMode="" mirrors the host's permissions.defaultMode (only when present).
# The CI host stub sets "auto", so settings.json must carry it plus the matching
# skipAutoPermissionPrompt opt-in flag. remoteControl=false still means no
# remoteControlAtStartup; `claude install` may add unrelated defaults — fine.
check "settings.json mirrors host permissions.defaultMode='auto' when option is empty" \
    bash -c "jq -e '.permissions.defaultMode == \"auto\"' '${TARGET_HOME}/.claude/settings.json'"

check "settings.json has no remoteControlAtStartup when remoteControl=false" \
    bash -c "
        if [ -f '${TARGET_HOME}/.claude/settings.json' ]; then
            jq -e '(.remoteControlAtStartup // null) != true' '${TARGET_HOME}/.claude/settings.json'
        fi
    "

check "settings.json has skipAutoPermissionPrompt=true (auto mirrored from host)" \
    bash -c "jq -e '.skipAutoPermissionPrompt == true' '${TARGET_HOME}/.claude/settings.json'"

check "settings.json has no statusLine when useHostStatusbar=false" \
    bash -c "
        if [ -f '${TARGET_HOME}/.claude/settings.json' ]; then
            jq -e '(.statusLine // null) == null' '${TARGET_HOME}/.claude/settings.json'
        fi
    "

check ".claude.json has no remoteDialogSeen when remoteControl=false" \
    bash -c "jq -e '(.remoteDialogSeen // null) != true' \
             '${TARGET_HOME}/.claude.json'"

# Workspace trust remains active (immer aktiv, kein Toggle)
check "workspace trust still applied" \
    bash -c "jq -e '.projects | to_entries | length > 0' \
             '${TARGET_HOME}/.claude.json'"

check "no remote-control daemon spawned (server option off)" \
    bash -c "! test -f '${TARGET_HOME}/.claude/remote-control.pid'"

reportResults
