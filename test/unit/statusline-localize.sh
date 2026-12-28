#!/usr/bin/env bash
# Unit test for localize_host_statusline_command (src/claude-code/_lib.sh).
# Runs without a container: sources the lib directly and checks the symlinks
# and the command rewrite for all three path spellings.
#
# Background: Claude Code's /statusline writes the command as an absolute
# host-home path (/home/<hostuser>/.claude/...) by default. The container
# user is a different one, so this path must be rewritten to
# ${TARGET_DIR}/<rel>, otherwise the status line points nowhere.
#
# shellcheck disable=SC2016,SC2088  # the tests pass literal ~ and $HOME
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="${HERE}/../../src/claude-code/_lib.sh"

# shellcheck source=src/claude-code/_lib.sh
. "$LIB"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok     - %s\n' "$1"; }
nok() { FAIL=$((FAIL+1)); printf 'NOT OK - %s\n' "$1"; }
assert_eq() { if [[ "$2" == "$3" ]]; then ok "$1"; else nok "$1 (expected [$3], got [$2])"; fi; }
assert_link() { if [[ -L "$2" && "$(readlink "$2")" == "$3" ]]; then ok "$1"; else nok "$1 (link $2 -> $(readlink "$2" 2>/dev/null) expected $3)"; fi; }
assert_nolink() { if [[ ! -e "$2" ]]; then ok "$1"; else nok "$1 ($2 unexpectedly exists)"; fi; }

setup() {
    ROOT="$(mktemp -d)"
    export TARGET_USER; TARGET_USER="$(id -un)"
    export TARGET_HOME="${ROOT}/home"
    export TARGET_DIR="${TARGET_HOME}/.claude"
    export HOST_CLAUDE_MOUNT="${ROOT}/host"
    mkdir -p "$TARGET_DIR" "${HOST_CLAUDE_MOUNT}/.claude"
}
teardown() { rm -rf "$ROOT"; }
host_script() { mkdir -p "$(dirname "${HOST_CLAUDE_MOUNT}/.claude/$1")"; printf '#!/bin/sh\necho x\n' > "${HOST_CLAUDE_MOUNT}/.claude/$1"; }

# Case 1: absolute host-home path -> rewrite + symlink
setup
host_script statusline-command.sh
localize_host_statusline_command "bash /home/hostuser/.claude/statusline-command.sh"
assert_eq   "abs: command rewritten to container path" "$STATUSLINE_COMMAND_LOCALIZED" "bash ${TARGET_DIR}/statusline-command.sh"
assert_link "abs: script symlinked into host mount" "${TARGET_DIR}/statusline-command.sh" "${HOST_CLAUDE_MOUNT}/.claude/statusline-command.sh"
teardown

# Case 2: ~/.claude path -> verbatim + symlink
setup
host_script statusline.sh
localize_host_statusline_command "~/.claude/statusline.sh"
assert_eq   "tilde: command left verbatim" "$STATUSLINE_COMMAND_LOCALIZED" "~/.claude/statusline.sh"
assert_link "tilde: script symlinked" "${TARGET_DIR}/statusline.sh" "${HOST_CLAUDE_MOUNT}/.claude/statusline.sh"
teardown

# Case 3: $HOME/.claude path -> verbatim + symlink
setup
host_script statusline.sh
localize_host_statusline_command '$HOME/.claude/statusline.sh'
assert_eq   "home: command left verbatim" "$STATUSLINE_COMMAND_LOCALIZED" '$HOME/.claude/statusline.sh'
assert_link "home: script symlinked" "${TARGET_DIR}/statusline.sh" "${HOST_CLAUDE_MOUNT}/.claude/statusline.sh"
teardown

# Case 4: nested rel + extra args (absolute) -> rewrite token only
setup
host_script scripts/status.sh
localize_host_statusline_command "bash /home/hostuser/.claude/scripts/status.sh --flag value"
assert_eq   "nested: only token rewritten, args preserved" "$STATUSLINE_COMMAND_LOCALIZED" "bash ${TARGET_DIR}/scripts/status.sh --flag value"
assert_link "nested: nested script symlinked" "${TARGET_DIR}/scripts/status.sh" "${HOST_CLAUDE_MOUNT}/.claude/scripts/status.sh"
teardown

# Case 5: source missing -> verbatim, no symlink
setup
localize_host_statusline_command "bash /home/hostuser/.claude/missing.sh"
assert_eq     "missing: command left verbatim" "$STATUSLINE_COMMAND_LOCALIZED" "bash /home/hostuser/.claude/missing.sh"
assert_nolink "missing: no symlink created" "${TARGET_DIR}/missing.sh"
teardown

# Case 6: empty command
setup
localize_host_statusline_command ""
assert_eq "empty: result empty" "$STATUSLINE_COMMAND_LOCALIZED" ""
teardown

# Case 7: no .claude path (npx) -> verbatim
setup
localize_host_statusline_command "npx -y ccusage statusline"
assert_eq "npx: command left verbatim" "$STATUSLINE_COMMAND_LOCALIZED" "npx -y ccusage statusline"
teardown

# Case 8: pre-existing regular file at target -> not overwritten, token verbatim
setup
host_script statusline.sh
printf 'regular\n' > "${TARGET_DIR}/statusline.sh"
localize_host_statusline_command "bash /home/hostuser/.claude/statusline.sh"
assert_eq "regfile: token left verbatim (no clobber)" "$STATUSLINE_COMMAND_LOCALIZED" "bash /home/hostuser/.claude/statusline.sh"
if [[ -f "${TARGET_DIR}/statusline.sh" && ! -L "${TARGET_DIR}/statusline.sh" ]]; then ok "regfile: existing regular file preserved"; else nok "regfile: existing regular file got replaced"; fi
teardown

# Case 9: /.claude/ inside a URL is NOT a whole-word path -> left verbatim, no symlink
setup
host_script y
localize_host_statusline_command "curl https://example/.claude/y"
assert_eq     "url: embedded /.claude/ not matched" "$STATUSLINE_COMMAND_LOCALIZED" "curl https://example/.claude/y"
assert_nolink "url: no spurious symlink" "${TARGET_DIR}/y"
teardown

# Case 10: /.claude/ embedded after VAR=/a:/b is NOT a whole word -> left verbatim
setup
host_script sl.sh
localize_host_statusline_command "PATH=/x:/home/u/.claude/sl.sh bash"
assert_eq     "embedded: VAR=...:/.claude/ not matched" "$STATUSLINE_COMMAND_LOCALIZED" "PATH=/x:/home/u/.claude/sl.sh bash"
assert_nolink "embedded: no spurious symlink" "${TARGET_DIR}/sl.sh"
teardown

# Case 11: two absolute host-home tokens sharing a prefix; only one exists ->
# the home prefix is remapped consistently (no substring corruption)
setup
host_script a
localize_host_statusline_command "run /home/u/.claude/a --extra /home/u/.claude/a.txt"
assert_eq     "multi: home prefix remapped consistently for both tokens" "$STATUSLINE_COMMAND_LOCALIZED" "run ${TARGET_DIR}/a --extra ${TARGET_DIR}/a.txt"
assert_link   "multi: existing token symlinked" "${TARGET_DIR}/a" "${HOST_CLAUDE_MOUNT}/.claude/a"
assert_nolink "multi: missing token not symlinked" "${TARGET_DIR}/a.txt"
teardown

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
