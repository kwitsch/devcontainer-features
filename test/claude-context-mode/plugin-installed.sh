#!/bin/bash
set -e

source dev-container-features-test-lib

# Lifecycle ran and container is healthy.
check "postStart staged" test -x /usr/local/share/claude-context-mode/postStart.sh

# CI forwards stub OAuth credentials (see .github/workflows/test.yaml), so the
# target user counts as logged in and postCreate installs the context-mode
# plugin. The plugin lands under the target user's ~/.claude/plugins — assert
# something context-mode-shaped exists there for any home.
#
# NOTE: the no-login soft-skip path (ctxmode_logged_in -> false) is NOT covered
# here: the credential bind-mount is global across all scenarios in a test run,
# so an unauthenticated state cannot be forced per-scenario.
check "context-mode plugin installed" bash -c 'grep -rqi "context-mode" /home/*/.claude/plugins 2>/dev/null'

reportResults
