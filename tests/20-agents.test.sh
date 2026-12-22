# The agent registry: resolution, aliases, per-agent passthrough, and the rule
# that an agent must never widen the sandbox beyond its own state directories.

requires none

# Fake binaries for the agents, first on PATH, so the checks below run on any
# machine, whatever is installed. The fake opencode reports the major version
# its agent expects: 1.x, or 2.x with STUB_OPENCODE_VERSION (dry_run_agent),
# which the version check only gets if it is passed into the sandbox.
stub_agents() {
    mkdir -p stubs
    printf '#!/bin/sh\nexit 0\n' > stubs/claude
    cp stubs/claude stubs/grok
    cp stubs/claude stubs/agy
    # shellcheck disable=SC2016  # expanded by the stub, not here
    printf '#!/bin/sh\necho "${STUB_OPENCODE_VERSION:-1.0.0}"\n' > stubs/opencode
    chmod +x stubs/claude stubs/grok stubs/agy stubs/opencode
    PATH="$PWD/stubs:$PATH"
}

# The agents to check against their fakes. The opencode agents ask their
# binary for its version inside a sandbox, so without a working bwrap they
# refuse to start, and there is no sandbox to inspect.
stubbed_agents() {
    printf '%s\n' agy bash claude grok
    bwrap_works && printf '%s\n' opencode opencode2
}

# dry_run, with the fake opencode reporting 2.x for opencode2.
dry_run_agent() {
    if [[ "$1" == opencode2 ]]; then
        STUB_OPENCODE_VERSION=2.0.0 dry_run "$@" --env STUB_OPENCODE_VERSION
    else
        dry_run "$@"
    fi
}

# --------------------------------------------------------------------------- #
# Resolution
# --------------------------------------------------------------------------- #

test_list_reports_the_builtin_agents() {
    run_ai --list
    assert_status 0 "$status" "--list should succeed"
    for agent in agy bash claude grok opencode opencode2; do
        assert_contains "$output" "$agent" "--list must report $agent"
    done
}

test_list_is_sorted() {
    run_ai --list
    local sorted
    sorted="$(printf '%s\n' "$output" | sort)"
    assert_eq "$sorted" "$output" "--list output should be sorted"
}

test_cc_is_an_alias_for_claude() {
    needs_agent claude
    # Compare against the real thing rather than grepping for a path: the
    # alias must produce an identical sandbox, not merely a similar one.
    dry_run cc; local via_alias="$output"
    dry_run claude; local direct="$output"
    assert_eq "$direct" "$via_alias" "cc must be identical to claude"
}

test_oc_is_an_alias_for_opencode() {
    bwrap_works || skip_test "the opencode agents need a working bwrap"
    stub_agents
    dry_run oc; local via_alias="$output"
    dry_run opencode; local direct="$output"
    assert_status 0 "$status" "$output"
    assert_eq "$direct" "$via_alias" "oc must be identical to opencode"
}

test_unknown_agent_is_rejected() {
    run_ai definitely-not-an-agent --dry-run
    [[ "$status" -ne 0 ]] || fail "unknown agent must not succeed"
    assert_contains "$output" "unknown agent" "should say what went wrong"
}

test_unknown_agent_lists_the_valid_ones() {
    # An error that does not tell you the alternatives makes you read the source.
    run_ai definitely-not-an-agent --dry-run
    assert_contains "$output" "claude" "error should list available agents"
}

# --------------------------------------------------------------------------- #
# Per-agent passthrough
# --------------------------------------------------------------------------- #

test_claude_passes_through_its_own_state() {
    needs_agent claude
    dry_run claude
    assert_contains "$output" "--bind-try $HOME/.claude $HOME/.claude" \
        "claude needs its config dir"
    assert_contains "$output" "--bind-try $HOME/.claude.json $HOME/.claude.json" \
        "claude needs its config file"
}

test_claude_gets_local_read_only() {
    # ~/.local holds installed tooling; the agent may read it but has no
    # business writing there.
    needs_agent claude
    dry_run claude
    assert_contains "$output" "--ro-bind-try $HOME/.local $HOME/.local" \
        "~/.local must be read-only"
}

test_claude_gets_no_host_cache_or_bun() {
    # ~/.cache is the sandbox's own now, and ~/.bun/bin is on the host's
    # PATH: neither may be the host's, writable.
    stub_agents
    for agent in claude bash; do
        dry_run "$agent"
        assert_not_contains "$output" "--bind-try $HOME/.cache " "$agent: host ~/.cache"
        assert_not_contains "$output" "--bind-try $HOME/.bun " "$agent: host ~/.bun"
    done
}

test_opencode_passes_through_its_three_state_dirs() {
    bwrap_works || skip_test "the opencode agents need a working bwrap"
    stub_agents
    dry_run opencode
    assert_status 0 "$status" "$output"
    for d in ".config/opencode" ".local/share/opencode" ".local/state/opencode"; do
        assert_contains "$output" "--bind $HOME/$d $HOME/$d" "opencode needs $d"
    done
    # Its cache holds packages it runs; the sandbox's own ~/.cache has it.
    assert_not_contains "$output" "--bind $HOME/.cache/opencode" \
        "~/.cache/opencode must not be the host's"
}

test_grok_passes_through_its_state() {
    needs_agent grok
    dry_run grok
    assert_contains "$output" "$HOME/.grok" "grok needs ~/.grok"
}

test_agy_passes_through_its_state() {
    needs_agent agy
    dry_run agy
    for d in ".gemini/antigravity-cli" ".gemini/config"; do
        assert_contains "$output" "--bind $HOME/$d $HOME/$d" "agy needs $d"
    done
    assert_contains "$output" "--setenv AGY_CLI_FORCE_FILE_TOKEN_STORAGE 1" \
        "agy must force file-based token storage inside the sandbox"
    assert_not_contains "$output" "--bind $HOME/.gemini $HOME/.gemini" \
        "agy must not bind all of ~/.gemini"
}

test_no_agent_writes_to_the_host_local_dir() {
    # ~/.local/bin is on the host's PATH.
    stub_agents
    for agent in $(stubbed_agents); do
        dry_run_agent "$agent"
        assert_status 0 "$status" "$agent: $output"
        assert_not_contains "$output" "--bind-try $HOME/.local " "$agent: rw ~/.local"
        assert_not_contains "$output" "--bind $HOME/.local " "$agent: rw ~/.local"
    done
}

test_agents_do_not_bind_the_whole_home() {
    # The most consequential mistake an agent function can make.
    stub_agents
    for agent in $(stubbed_agents); do
        dry_run_agent "$agent"
        assert_status 0 "$status" "$agent: $output"
        assert_not_contains "$output" "--bind $HOME $HOME" \
            "$agent must not bind all of HOME"
        assert_not_contains "$output" "--bind-try $HOME $HOME" \
            "$agent must not bind all of HOME"
    done
}

test_agents_do_not_bind_ssh_or_gnupg() {
    # Nothing in the registry has any reason to reach these, and an agent that
    # did would hand over the user's keys.
    stub_agents
    for agent in $(stubbed_agents); do
        dry_run_agent "$agent"
        assert_status 0 "$status" "$agent: $output"
        assert_not_contains "$output" "$HOME/.ssh" "$agent must not see ~/.ssh"
        assert_not_contains "$output" "$HOME/.gnupg" "$agent must not see ~/.gnupg"
    done
}

test_every_agent_sets_a_command_to_run() {
    # An agent function that forgets EXEC_CMD would produce a sandbox with
    # nothing in it; the wrapper is supposed to catch that.
    stub_agents
    for agent in $(stubbed_agents); do
        dry_run_agent "$agent"
        assert_status 0 "$status" "$agent: $output"
        assert_contains "$output" " -- " "$agent must produce a command"
    done
}

test_agent_binds_are_applied_after_the_working_directory() {
    # Agent state dirs are mounted last so they cannot be shadowed by the
    # common binds, and so they cannot shadow the working directory.
    needs_agent claude
    dry_run claude
    local before="${output%%--bind-try $HOME/.claude*}"
    assert_contains "$before" "--bind $PWD $PWD" \
        "working dir must be bound before agent dirs"
}
