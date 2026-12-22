# scripts/check-sandboxed.py: finds agent processes and tells sandboxed ones
# from those running directly on the host (relative to the test's own PID
# namespace). The "agents" are stub scripts that just sleep; they live in the
# test's working directory, which the sandbox binds in, and run as
# `/bin/sh $PWD/<name> ...`, like an npm-installed agent runs under node.

requires bwrap

CHECK="$REPO_ROOT/scripts/check-sandboxed.py"

check() {
    set +e
    output="$(python3 -I "$CHECK" "$@" 2>&1)"
    status=$?
    set -e
}

make_stub() {
    command -v python3 >/dev/null 2>&1 || skip_test "python3 is not installed"
    printf '#!/bin/sh\nsleep 30 >/dev/null 2>&1\n' > "$1"
    chmod +x "$1"
}

# Wait until $1 stub processes run. Only the stubs themselves count: the
# ai-bwrap and bwrap processes starting them carry the path in their
# command lines too.
wait_for_stubs() {
    local i
    for i in $(seq 50); do
        [[ "$(pgrep -fc "^/bin/sh $PWD/")" -ge "$1" ]] && return 0
        sleep 0.1
    done
    fail "the stub processes did not start"
}

stop_stubs() {
    pkill -f "^/bin/sh $PWD/" 2>/dev/null || true
    wait 2>/dev/null || true
}

test_nothing_running_is_ok() {
    make_stub opencode
    check stub-name-that-never-runs
    assert_status 0 "$status"
    assert_contains "$output" "no running stub-name-that-never-runs processes"
}

test_unsandboxed_process_is_flagged() {
    make_stub opencode
    "$PWD/opencode" serve --service &
    wait_for_stubs 1
    check opencode
    stop_stubs
    assert_status 1 "$status"
    assert_contains "$output" "NOT SANDBOXED  opencode shared service"
}

test_sandboxed_processes_are_recognised() {
    make_stub opencode
    "$AI_BWRAP" bash --net none -- -c "$PWD/opencode serve --stdio --port 0" >/dev/null 2>&1 &
    "$AI_BWRAP" bash -- -c "$PWD/opencode --standalone" >/dev/null 2>&1 &
    wait_for_stubs 2
    check opencode
    stop_stubs
    assert_status 0 "$status"
    assert_contains "$output" "sandboxed      opencode private server  net: own"
    assert_contains "$output" "sandboxed      opencode client          net: host"
    assert_contains "$output" "started in $PWD"
    assert_not_contains "$output" "NOT SANDBOXED"
}

test_all_known_agents_are_checked_by_default() {
    make_stub claude
    make_stub codex
    "$PWD/claude" &
    "$AI_BWRAP" bash -- -c "$PWD/codex" >/dev/null 2>&1 &
    wait_for_stubs 2
    check
    stop_stubs
    # Other agents may run too (the one running these tests, say), so look
    # only at the stubs' lines.
    assert_status 1 "$status"
    local stubs
    stubs="$(grep -B1 -F "/bin/sh $PWD/" <<<"$output" || true)"
    assert_contains "$stubs" "NOT SANDBOXED  claude"
    assert_contains "$stubs" "sandboxed      codex"
    assert_contains "$output" "AI agent processes"
}

test_files_named_like_an_agent_do_not_match() {
    # An editor on opencode.json, or a pager on a file named opencode, is
    # not an agent; neither is a shell running inline code that mentions
    # one. Each fake blocks opening a FIFO, so it stays alive while checked.
    command -v python3 >/dev/null 2>&1 || skip_test "python3 is not installed"
    mkdir d
    mkfifo opencode.json d/opencode
    (exec -a vim cat "$PWD/opencode.json") &
    (exec -a less cat "$PWD/d/opencode") &
    bash -c "cat $PWD/d/opencode; : $PWD/opencode" &
    local fakes="^(vim|less|cat|bash -c cat) $PWD/" i
    for i in $(seq 50); do
        [[ "$(pgrep -fc "$fakes")" -ge 3 ]] && break
        sleep 0.1
    done
    check opencode
    pkill -f "$fakes" 2>/dev/null || true
    wait 2>/dev/null || true
    assert_status 0 "$status"
    assert_contains "$output" "no running opencode processes"
}
