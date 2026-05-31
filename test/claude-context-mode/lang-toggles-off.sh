#!/bin/bash
set -e

source dev-container-features-test-lib

# Toggled OFF -> these runtimes were NOT installed by this Feature.
# (Use a non-login shell so we test the Feature's own provisioning, not some
# pre-existing base-image binary; base:ubuntu ships neither R nor elixir.)
check "R toggled off"      bash -c '! command -v R'
check "elixir toggled off" bash -c '! command -v elixir'

# Untouched defaults remain installed.
check "perl still present" bash -c 'command -v perl'
check "bun still present"  bash -c 'command -v bun || test -x /usr/local/bin/bun'

reportResults
