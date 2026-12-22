# OpenCode V1 (opencode) and V2 (opencode2): both install the command
# `opencode`, so each agent checks the major version and V2 gets its own
# server-isolating setup. The version check runs the binary in a throwaway
# sandbox, so this tier needs bwrap; the binary itself is a stub.

requires bwrap

# A fake `opencode` on PATH that reports version $1.
stub_opencode() {
    mkdir -p stubs
    printf '#!/bin/sh\necho "%s"\n' "$1" > stubs/opencode
    chmod +x stubs/opencode
    PATH="$PWD/stubs:$PATH"
}

test_opencode_accepts_v1() {
    stub_opencode 1.18.29
    dry_run opencode
    assert_status 0 "$status"
    assert_contains "$output" "--bind $HOME/.local/state/opencode $HOME/.local/state/opencode"
}

test_opencode_refuses_v2() {
    # Run the V1 way, V2 would use the host's shared service: tools unsandboxed.
    stub_opencode 2.0.29
    dry_run opencode
    [[ "$status" -ne 0 ]] || fail "opencode must refuse a V2 binary"
    assert_contains "$output" "opencode2"
}

test_opencode2_refuses_v1() {
    stub_opencode 1.18.29
    dry_run opencode2
    [[ "$status" -ne 0 ]] || fail "opencode2 must refuse a V1 binary"
    assert_contains "$output" "not 2.x"
}

test_opencode_accepts_an_unreadable_version_with_a_warning() {
    # A development build may report no version; it ran before there was a
    # check, so opencode only warns.
    stub_opencode dev
    dry_run opencode
    assert_status 0 "$status" "$output"
    assert_contains "$output" "cannot tell which OpenCode version"
    assert_contains "$output" "opencode2"
}

test_opencode2_refuses_an_unreadable_version() {
    stub_opencode "something went wrong"
    dry_run opencode2
    [[ "$status" -ne 0 ]] || fail "an unreadable version must be refused"
    assert_contains "$output" "cannot tell which OpenCode version"
}

test_sandbox_failure_is_reported_as_such() {
    # A bwrap that cannot start must not be reported as an unreadable
    # OpenCode version.
    stub_opencode 2.0.29
    printf '#!/bin/sh\necho "bwrap: No permissions to create new namespace" >&2\nexit 1\n' > stubs/bwrap
    chmod +x stubs/bwrap
    dry_run opencode2
    [[ "$status" -ne 0 ]] || fail "a failing bwrap must stop the agent"
    assert_contains "$output" "cannot start a sandbox to check the OpenCode version"
    assert_contains "$output" "No permissions to create new namespace"
    assert_not_contains "$output" "cannot tell which OpenCode version"
    assert_not_contains "$output" "is not visible inside the sandbox"
}

test_version_formats() {
    local v
    for v in "2.0.29" "v2.1.0" "opencode 2.2.6" "opencode-cli/2.0.30 linux-x64"; do
        stub_opencode "$v"
        dry_run opencode2
        assert_status 0 "$status" "version string '$v'"
    done
}

test_version_check_is_confined() {
    # The stub reports a version only if the check confines it like the
    # sandbox proper, read-only and offline, with the environment and masks
    # of the sandbox; otherwise it names what it could reach, and the check,
    # and so the dry run, fails. /proc/net/dev, unlike /sys/class/net, shows
    # the reader's own network namespace.
    local secret
    secret="$(mktemp "$HOME/.ai-bwrap-test.XXXXXX")"
    printf 'SECRET=1\n' > .env
    mkdir -p stubs
    cat > stubs/opencode <<STUB
#!/bin/sh
[ -e "$secret" ] && { echo "sees-home"; exit 0; }
[ -n "\$AI_BWRAP_TEST_SECRET" ] && { echo "sees-env-secret"; exit 0; }
[ -s "$PWD/.env" ] && { echo "sees-masked-file"; exit 0; }
[ -d /var ] && { echo "sees-the-host-root"; exit 0; }
[ -n "\$(ls -A /run)" ] && { echo "sees-run"; exit 0; }
touch "\$HOME/.ai-bwrap-probe" 2>/dev/null && { echo "home-writable"; exit 0; }
touch "$PWD/probe" 2>/dev/null && { echo "workdir-writable"; exit 0; }
grep -v '^ *lo:' /proc/net/dev | grep -q : && { echo "has-net"; exit 0; }
echo 2.0.0
STUB
    chmod +x stubs/opencode
    PATH="$PWD/stubs:$PATH"
    AI_BWRAP_TEST_SECRET=1 dry_run opencode2 --mask .env
    rm -f "$secret" "$HOME/.ai-bwrap-probe"
    assert_status 0 "$status" "the version check must be confined like the sandbox: $output"
}

test_binary_the_sandbox_cannot_see_is_reported() {
    # Outside every directory the sandbox binds, the binary could not run
    # there either: say so rather than fail to read its version.
    stub_opencode 2.0.29
    mkdir w && cd w
    dry_run opencode2
    [[ "$status" -ne 0 ]] || fail "a binary invisible in the sandbox must be refused"
    assert_contains "$output" "is not visible inside the sandbox"
    assert_contains "$output" "--ro-bind DIR"
}

test_version_check_sees_extra_binds() {
    # ... and binding its directory, as the message says, is enough.
    stub_opencode 2.0.29
    mkdir w && cd w
    dry_run opencode2 --ro-bind "$OLDPWD/stubs"
    assert_status 0 "$status" "$output"
}

test_version_check_sees_the_agents_binds() {
    # OPENCODE2_BIN outside the working directory is visible through the
    # agent's own bind of it.
    mkdir v2 w
    printf '#!/bin/sh\necho 2.0.29\n' > v2/opencode
    chmod +x v2/opencode
    cd w
    OPENCODE2_BIN="$OLDPWD/v2/opencode" dry_run opencode2
    assert_status 0 "$status" "$output"
}

test_opencode2_runs_standalone() {
    stub_opencode 2.0.29
    dry_run opencode2
    assert_status 0 "$status"
    assert_contains "$output" "opencode --standalone"
}

test_opencode2_hides_the_service_registration() {
    stub_opencode 2.0.29
    dry_run opencode2
    assert_contains "$output" "--tmpfs $HOME/.local/state/opencode"
    assert_not_contains "$output" "--bind $HOME/.local/state/opencode"
    for d in ".config/opencode" ".local/share/opencode"; do
        assert_contains "$output" "--bind $HOME/$d $HOME/$d" "opencode2 needs $d"
    done
    assert_not_contains "$output" "--bind $HOME/.cache/opencode"
}

test_opencode2_drops_host_server_passwords() {
    # The private server gets its password from OpenCode itself; one from
    # the host's environment must not follow the agent into the sandbox.
    stub_opencode 2.0.29
    OPENCODE_PASSWORD=host-secret OPENCODE_SERVER_PASSWORD=host-secret dry_run opencode2
    assert_contains "$output" "--unsetenv OPENCODE_SERVER_PASSWORD --unsetenv OPENCODE_PASSWORD"
    assert_not_contains "$output" "--setenv OPENCODE_PASSWORD"
}

test_oc2_is_an_alias_for_opencode2() {
    stub_opencode 2.0.29
    dry_run oc2; local via_alias="$output"
    dry_run opencode2
    assert_eq "$output" "$via_alias" "oc2 must be identical to opencode2"
}

test_opencode2_bin_selects_and_binds_a_v2_binary() {
    stub_opencode 1.18.29            # V1 on PATH
    mkdir -p v2
    printf '#!/bin/sh\necho 2.0.29\n' > v2/opencode
    chmod +x v2/opencode
    OPENCODE2_BIN="$PWD/v2/opencode" dry_run opencode2
    assert_status 0 "$status"
    assert_contains "$output" "--ro-bind $PWD/v2/opencode $PWD/v2/opencode"
    assert_contains "$output" "$PWD/v2/opencode --standalone"
}

test_opencode2_bin_must_be_executable() {
    OPENCODE2_BIN="$PWD/missing" dry_run opencode2
    [[ "$status" -ne 0 ]] || fail "a missing OPENCODE2_BIN must fail"
    assert_contains "$output" "OPENCODE2_BIN"
}
