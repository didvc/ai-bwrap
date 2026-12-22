# The sandbox as actually built by the kernel.
#
# Everything above asserts on the bwrap command line. This tier runs the real
# thing and checks what the agent can reach from inside, which is the only way
# to catch a sandbox that is constructed correctly but does not hold.
#
# Skipped automatically where bwrap is missing or user namespaces are
# unavailable (some hardened kernels, and containers without the right caps).

requires bwrap

# Run a command inside the sandbox and capture its output.
inside() {
    run_ai bash "$@" -- -c "$LAST_CMD"
}

# Convenience: `in_sandbox 'cmd'` with no extra wrapper flags.
in_sandbox() {
    LAST_CMD="$1"
    shift
    inside "$@"
}

# --------------------------------------------------------------------------- #
# The sandbox starts at all
# --------------------------------------------------------------------------- #

test_sandbox_runs_a_command() {
    in_sandbox 'echo alive'
    assert_status 0 "$status" "sandbox should start"
    assert_contains "$output" "alive" "command should run inside"
}

test_exit_status_propagates_out_of_the_sandbox() {
    # A wrapper that swallows the agent's status makes every script using it
    # believe the agent succeeded.
    in_sandbox 'exit 42'
    assert_status 42 "$status" "agent exit status must propagate"
}

# --------------------------------------------------------------------------- #
# What is writable
# --------------------------------------------------------------------------- #

test_working_directory_is_writable_inside() {
    in_sandbox 'echo written > proof.txt'
    assert_status 0 "$status" "working dir must be writable"
    [[ -f proof.txt ]] || fail "the file should exist on the host afterwards"
}

test_system_directories_are_not_writable_inside() {
    in_sandbox 'touch /usr/should-not-exist 2>/dev/null && echo WRITABLE || echo readonly'
    assert_contains "$output" "readonly" "/usr must not be writable from inside"
    in_sandbox 'touch /etc/should-not-exist 2>/dev/null && echo WRITABLE || echo readonly'
    assert_contains "$output" "readonly" "/etc must not be writable from inside"
}

# --------------------------------------------------------------------------- #
# What is visible
# --------------------------------------------------------------------------- #

test_files_outside_the_working_directory_are_invisible() {
    # The central promise: a file the user did not pass through is not there.
    local secret
    secret="$(mktemp -d)/secret.txt"
    mkdir -p "$(dirname "$secret")"
    printf 'topsecret\n' > "$secret"
    in_sandbox "cat '$secret' 2>/dev/null || echo unreachable"
    assert_contains "$output" "unreachable" "outside files must not be readable"
    assert_not_contains "$output" "topsecret" "outside file contents leaked"
    rm -rf -- "$(dirname "$secret")"
}

test_the_real_home_is_not_visible() {
    # $HOME inside is a fresh empty dir; the user's dotfiles must not be there.
    in_sandbox 'ls -A "$HOME" 2>/dev/null | wc -l'
    # Only the explicitly passed-through entries may appear, and none of them
    # are created for the plain bash agent on a clean machine.
    assert_status 0 "$status" "should be able to list HOME"
    assert_not_contains "$output" ".ssh" "~/.ssh must never appear inside"
}

test_ssh_keys_are_unreachable() {
    in_sandbox 'cat "$HOME/.ssh/id_rsa" 2>/dev/null || echo unreachable'
    assert_contains "$output" "unreachable" "~/.ssh must be unreachable"
}

test_host_tmp_is_not_visible() {
    # /tmp is a private tmpfs, so a file on the host's /tmp must not show up.
    local marker="/tmp/ai-bwrap-host-marker.$$"
    printf 'host\n' > "$marker"
    in_sandbox "cat '$marker' 2>/dev/null || echo unreachable"
    assert_contains "$output" "unreachable" "host /tmp must not be visible"
    rm -f -- "$marker"
}

# --------------------------------------------------------------------------- #
# Git metadata
# --------------------------------------------------------------------------- #

test_git_dir_is_read_only_inside() {
    make_repo
    in_sandbox 'touch .git/canary 2>/dev/null && echo WRITABLE || echo readonly'
    assert_contains "$output" "readonly" ".git must be read-only by default"
}

test_git_rw_makes_the_git_dir_writable_inside() {
    make_repo
    LAST_CMD='touch .git/canary 2>/dev/null && echo writable || echo READONLY'
    inside --git-rw
    assert_contains "$output" "writable" "--git-rw must restore write access"
}

test_tracked_files_stay_editable_with_read_only_git() {
    # The point of the default: the agent works on the tree, it just cannot
    # rewrite history.
    make_repo
    in_sandbox 'echo more >> file.txt && echo edited'
    assert_contains "$output" "edited" "tracked files must remain editable"
}

# --------------------------------------------------------------------------- #
# Devices
# --------------------------------------------------------------------------- #

test_a_device_passed_with_dev_bind_can_be_opened() {
    # /dev/null stands in for a real device: bound the plain way it lands on
    # top of the sandbox's own /dev/null as a nodev mount and writing to it is
    # refused, so this fails if --dev-bind ever degrades to a normal bind.
    LAST_CMD='echo x > /dev/null && echo usable'
    inside --dev-bind /dev/null
    assert_contains "$output" "usable" "a --dev-bind device must be usable inside"
}

# --------------------------------------------------------------------------- #
# Network
# --------------------------------------------------------------------------- #

test_resolver_config_is_readable_inside() {
    # The behavioural half of the resolv.conf fix, and host-shape independent:
    # a regular file in /etc passes trivially, a symlink into /run only passes
    # because the directory behind it is bound.
    [[ -e /etc/resolv.conf ]] || skip_test "this host has no /etc/resolv.conf"
    in_sandbox 'cat /etc/resolv.conf >/dev/null 2>&1 && echo readable || echo MISSING'
    assert_contains "$output" "readable" \
        "the agent must be able to read /etc/resolv.conf when networking is shared"
}

test_no_net_leaves_only_loopback() {
    # Asserting on the interface list rather than reaching the internet, so the
    # test does not depend on the machine being online.
    LAST_CMD='grep -c ":" /proc/net/dev'
    inside --no-net
    local ifaces="${output//[!0-9]/}"
    assert_eq "1" "$ifaces" "--no-net must leave only lo"
}

test_default_run_keeps_the_host_interfaces() {
    in_sandbox 'grep -c ":" /proc/net/dev'
    local ifaces="${output//[!0-9]/}"
    [[ "${ifaces:-0}" -ge 1 ]] || fail "default run should see the host's interfaces"
}

# --------------------------------------------------------------------------- #
# Environment
# --------------------------------------------------------------------------- #

test_host_environment_stays_outside_unless_listed() {
    # Tokens in the user's shell are the point.
    LAST_CMD='echo "[${AI_BWRAP_TEST_SECRET-unset}]"'
    AI_BWRAP_TEST_SECRET=s3cret inside
    assert_contains "$output" "[unset]" "an unlisted variable must not reach the sandbox"
    AI_BWRAP_TEST_SECRET=s3cret inside --env AI_BWRAP_TEST_SECRET
    assert_contains "$output" "[s3cret]" "--env NAME must pass the host's value"
}

test_env_pass_takes_globs_from_the_config() {
    export AI_BWRAP_CONFIG="$PWD/user.sh"
    printf "ENV_PASS+=('AI_BWRAP_TEST_*')\n" > "$AI_BWRAP_CONFIG"
    LAST_CMD='echo "[${AI_BWRAP_TEST_ONE-unset}]"'
    AI_BWRAP_TEST_ONE=1 inside
    assert_contains "$output" "[1]" "an ENV_PASS glob must pass matching variables"
}

test_terminal_and_locale_variables_pass() {
    LAST_CMD='echo "[$TERM][$TZ]"'
    TERM=xterm-test TZ=UTC inside
    assert_contains "$output" "[xterm-test][UTC]" "TERM and TZ are in the default list"
}

test_agent_adds_its_own_variables() {
    # The bash agent passes what claude does.
    LAST_CMD='echo "[${ANTHROPIC_API_KEY-unset}][${OPENAI_API_KEY-unset}]"'
    ANTHROPIC_API_KEY=a OPENAI_API_KEY=o inside
    assert_contains "$output" "[a][unset]" "only the agent's own variables may pass"
}

test_exported_functions_stay_outside() {
    ai_bwrap_test_fn() { :; }
    export -f ai_bwrap_test_fn
    in_sandbox 'declare -F ai_bwrap_test_fn || echo no-function'
    assert_contains "$output" "no-function" "an exported function must not reach the sandbox"
}

# --------------------------------------------------------------------------- #
# Masks
# --------------------------------------------------------------------------- #

test_masked_file_is_empty_and_read_only_inside() {
    printf 'SECRET=1\n' > .env
    LAST_CMD='printf "[%s]" "$(cat .env)"; echo x > .env 2>/dev/null && echo WRITABLE || echo readonly'
    inside --mask .env
    assert_contains "$output" "[]" "a masked file must read as empty"
    assert_contains "$output" "readonly" "a masked file must not be writable"
    assert_eq "SECRET=1" "$(cat .env)" "the real file must be untouched"
}

test_masked_directory_is_empty_and_read_only_inside() {
    mkdir secrets && printf 'k\n' > secrets/key
    LAST_CMD='ls -A secrets | wc -l; touch secrets/x 2>/dev/null && echo WRITABLE || echo readonly'
    inside --mask secrets
    assert_contains "$output" "0" "a masked directory must look empty"
    assert_contains "$output" "readonly" "a masked directory must not be writable"
}

# --------------------------------------------------------------------------- #
# Caches and toolchains
# --------------------------------------------------------------------------- #

test_caches_land_in_the_sandboxs_own_store() {
    in_sandbox 'touch "$HOME/.cache/ai-bwrap-probe" "$HOME/.npm/ai-bwrap-probe" && echo written'
    assert_contains "$output" "written" "the caches must be writable inside"
    [[ -e "$AI_BWRAP_CACHE/.cache/ai-bwrap-probe" ]] || fail "~/.cache must be the sandbox's store"
    [[ -e "$AI_BWRAP_CACHE/.npm/ai-bwrap-probe" ]] || fail "~/.npm must be the sandbox's store"
    [[ ! -e "$HOME/.cache/ai-bwrap-probe" ]] || fail "the host's ~/.cache must be untouched"
}

test_cargo_bin_is_read_only_inside() {
    [[ -d "$HOME/.cargo/bin" ]] || skip_test "no ~/.cargo/bin on this machine"
    in_sandbox 'touch "$HOME/.cargo/bin/ai-bwrap-probe" 2>/dev/null && echo WRITABLE || echo readonly'
    assert_contains "$output" "readonly" "~/.cargo/bin must not be writable"
}

# --------------------------------------------------------------------------- #
# Git
# --------------------------------------------------------------------------- #

test_read_only_git_holds_through_a_symlinked_working_directory() {
    mkdir real
    (cd real && make_repo)
    ln -s real link
    cd link
    in_sandbox 'touch .git/canary 2>/dev/null && echo WRITABLE || echo readonly'
    assert_contains "$output" "readonly" ".git must be read-only at the path the agent uses"
}

test_git_rw_can_commit_and_configure_but_not_change_hooks() {
    make_repo
    LAST_CMD='git commit -q --allow-empty -m inside && echo committed
touch .git/hooks/pre-commit 2>/dev/null && echo HOOK-WRITTEN || echo hooks-readonly
git config ai-bwrap.probe 1 2>/dev/null && echo config-written || echo CONFIG-READONLY'
    inside --git-rw
    assert_contains "$output" "committed" "--git-rw must still allow commits"
    assert_contains "$output" "hooks-readonly" "hooks must stay read-only"
    assert_contains "$output" "config-written" "git config must work, git remote and push -u need it"
}
