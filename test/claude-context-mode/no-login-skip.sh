#!/bin/bash
set -e

source dev-container-features-test-lib

# Lifecycle ran and container is healthy.
check "postStart staged" test -x /usr/local/share/claude-context-mode/postStart.sh

# No credentials forwarded -> context-mode plugin must be absent. The plugin
# would live under the target user's ~/.claude/plugins; assert nothing
# context-mode-shaped exists there for any home.
check "no context-mode plugin installed" bash -c '! grep -rqi "context-mode" /home/*/.claude/plugins 2>/dev/null'

reportResults
