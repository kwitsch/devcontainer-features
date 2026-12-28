#!/usr/bin/env bats
# Claude Code hooks of this repository (.claude/hooks/).
bats_require_minimum_version 1.5.0

setup() {
    load helper
    setup_sandbox
    HOOKS="$REPO_ROOT/.claude/hooks"
    PROJECT="$SANDBOX/project"
    mkdir -p "$PROJECT/src/demo"
    git -C "$PROJECT" init -q
    git -C "$PROJECT" remote add origin git@github.com:owner/repo.git
    write_stub npx "printf '%s\n' \"\$*\" >> '$SANDBOX/npx.calls'; echo generated > src/demo/README.md"
}

hook() {
    jq -n --arg tool "$2" --arg path "$3" --arg cwd "$PROJECT" \
        '{tool_name: $tool, cwd: $cwd, tool_input: {file_path: $path}}' | "$HOOKS/$1.sh"
}

@test "edits of a generated Feature README are denied" {
    run hook block-feature-readme-edit Edit /repo/src/claude-code/README.md
    [ "$(jq -r .hookSpecificOutput.permissionDecision <<< "$output")" = "deny" ]
}

@test "other files and tools are allowed" {
    [ -z "$(hook block-feature-readme-edit Edit /repo/README.md)" ]
    [ -z "$(hook block-feature-readme-edit Edit /repo/src/claude-code/NOTES.md)" ]
    [ -z "$(hook block-feature-readme-edit Read /repo/src/claude-code/README.md)" ]
}

@test "an edit of NOTES.md regenerates the README and reports a change once" {
    run --separate-stderr hook regenerate-feature-readme Edit "$PROJECT/src/demo/NOTES.md"
    [ "$status" -eq 0 ]
    [[ "$(jq -r .hookSpecificOutput.additionalContext <<< "$output")" == *src/demo/README.md* ]]
    grep -q -- "--namespace owner/repo" "$SANDBOX/npx.calls"

    run --separate-stderr hook regenerate-feature-readme Edit "$PROJECT/src/demo/NOTES.md"
    [ "$output" = "" ]
}

@test "edits elsewhere regenerate nothing" {
    hook regenerate-feature-readme Edit "$PROJECT/src/demo/install.sh"
    [ ! -e "$SANDBOX/npx.calls" ]
}
