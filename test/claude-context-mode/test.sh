#!/bin/bash
set -e

source dev-container-features-test-lib

# Lifecycle scripts staged
check "postCreate staged" test -x /usr/local/share/claude-context-mode/postCreate.sh
check "postStart staged"  test -x /usr/local/share/claude-context-mode/postStart.sh
check "lib staged"        test -f /usr/local/share/claude-context-mode/_lib_ctxmode.sh
check "config.env staged" test -f /usr/local/share/claude-context-mode/config.env

# dependsOn runtimes (always present)
check "node present"   bash -lc 'command -v node'
check "node >= 22.5"   bash -lc 'v=$(node -p "process.versions.node"); maj=${v%%.*}; rest=${v#*.}; min=${rest%%.*}; [ "$maj" -gt 22 ] || { [ "$maj" -eq 22 ] && [ "$min" -ge 5 ]; }'
check "python present" bash -lc 'command -v python3 || command -v python'
check "ruby present"   bash -lc 'command -v ruby'
check "go present"     bash -lc 'command -v go'
check "rust present"   bash -lc 'command -v rustc || command -v cargo'
check "php present"    bash -lc 'command -v php'
check "dotnet present" bash -lc 'command -v dotnet'

# Directly-installed runtimes (default-on toggles)
check "perl present"   bash -lc 'command -v perl'
check "R present"      bash -lc 'command -v R'
check "elixir present" bash -lc 'command -v elixir'
check "bun present"    bash -lc 'command -v bun || test -x /usr/local/bin/bun'

reportResults
