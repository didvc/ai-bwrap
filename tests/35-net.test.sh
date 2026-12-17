# --net modes, and the filter that --net internet builds.
#
# These assert on the generated command line, so pasta, nft and ip are stubbed
# out: the wrapper only checks that they are on PATH before building it.

requires none

stub_net_tools() {
    mkdir -p stubs
    printf '#!/bin/sh\nexit 0\n' > stubs/pasta
    cp stubs/pasta stubs/nft
    cp stubs/pasta stubs/ip
    chmod +x stubs/pasta stubs/nft stubs/ip
    PATH="$PWD/stubs:$PATH"
}

# The nft ruleset handed to the inner shell (the argument after its $0).
nft_rules() {
    local -a argv
    eval "argv=($output)"
    local i
    for i in "${!argv[@]}"; do
        [[ "${argv[i]}" == ai-bwrap-net ]] && { printf '%s' "${argv[i + 1]}"; return; }
    done
}

test_host_is_the_default() {
    dry_run bash
    assert_contains "$output" "--share-net"
    assert_not_contains "$output" "pasta"
}

test_net_none_matches_no_net() {
    dry_run bash --net none; local a="$output"
    dry_run bash --no-net
    assert_eq "$output" "$a" "--net none and --no-net must agree"
}

test_unknown_mode_is_an_error() {
    run_ai bash --net intranet --dry-run
    [[ "$status" -ne 0 ]] || fail "unknown mode must fail"
    assert_contains "$output" "unknown network mode"
}

test_filtered_modes_need_pasta_and_nft() {
    # A PATH with everything the wrapper uses except pasta and nft.
    mkdir -p bin
    local t mode
    for t in bash env bwrap git id realpath grep sed awk sort mkdir dirname basename paste; do
        command -v "$t" >/dev/null 2>&1 && ln -s "$(command -v "$t")" "bin/$t"
    done
    for mode in internet allowlist; do
        PATH="$PWD/bin" run_ai bash --net "$mode" --net-allow 10.0.0.5 --dry-run
        [[ "$status" -ne 0 ]] || fail "missing pasta must fail with --net $mode"
        assert_contains "$output" "--net $mode needs 'pasta'"
        assert_contains "$output" "--net none"
    done
}

test_internet_refuses_without_ip() {
    # Without ip the host's subnets cannot be found. Carrying on would leave
    # a LAN on public addresses reachable, with nothing said about it.
    stub_net_tools
    rm stubs/ip
    mkdir -p bin
    local t
    for t in bash env bwrap git id realpath grep sed awk sort mkdir dirname basename; do
        command -v "$t" >/dev/null 2>&1 && ln -s "$(command -v "$t")" "bin/$t"
    done
    PATH="$PWD/stubs:$PWD/bin" run_ai bash --net internet --dry-run
    [[ "$status" -ne 0 ]] || fail "missing ip must fail"
    assert_contains "$output" "needs 'ip'"

    echo 'NET_BLOCK_LOCAL_SUBNETS=false' > cfg.sh
    AI_BWRAP_CONFIG="$PWD/cfg.sh" PATH="$PWD/stubs:$PWD/bin" run_ai bash --net internet --dry-run
    assert_status 0 "$status" "ip is only needed for the local subnets"
}

test_internet_runs_bwrap_inside_pasta() {
    stub_net_tools
    dry_run bash --net internet
    assert_status 0 "$status"
    [[ "$output" == pasta\ * ]] || fail "command must start with pasta: ${output:0:80}"
    # No path from the sandbox to the host's own services.
    assert_contains "$output" "-t none -u none -T none -U none"
    assert_contains "$output" "--no-map-gw"
}

test_host_ports_are_forwarded_and_nothing_else() {
    stub_net_tools
    dry_run bash --net internet --net-host-port 13306 --net-host-port 08000-8099 --net-host-port 5432-5432
    assert_status 0 "$status"
    # Comma-joined into one spec per protocol; dry-run quotes the commas.
    assert_contains "$output" '-T 13306\,8000-8099\,5432 -U 13306\,8000-8099\,5432'
    assert_contains "$output" "-t none -u none"
}

test_host_ports_from_config() {
    stub_net_tools
    cat > cfg.sh <<'CFG'
NET_HOST_PORTS+=(13306)
CFG
    AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash --net internet
    assert_contains "$output" "-T 13306 -U 13306"
}

test_invalid_host_ports_are_rejected() {
    stub_net_tools
    local bad
    for bad in '' 0 65536 foo 10-5 1- -5 '1,2' 'auto' 'none' '127.0.0.1:80'; do
        run_ai bash --dry-run --net internet --net-host-port "$bad"
        [[ "$status" -ne 0 ]] || fail "'$bad' must be rejected"
    done
}

test_internet_drops_all_capabilities_in_a_nested_userns() {
    # Without both, the agent would be root over pasta's namespace and could
    # simply flush the filter.
    stub_net_tools
    dry_run bash --net internet
    assert_contains "$output" "--unshare-user --uid $(id -u) --gid $(id -g)"
    assert_contains "$output" "--cap-drop ALL"
    assert_contains "$output" "--share-net"
}

test_internet_blocks_private_ranges_and_allows_exceptions() {
    stub_net_tools
    dry_run bash --net internet --net-allow 10.1.2.3:3128 --net-allow '[fd00::1]:443' --net-allow 10.9.0.0/16
    local rules
    rules="$(nft_rules)"
    for cidr in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 fc00::/7 fe80::/10; do
        assert_contains "$rules" "daddr $cidr reject" "$cidr must be blocked"
    done
    assert_contains "$rules" "ip daddr 10.1.2.3 tcp dport 3128 accept"
    assert_contains "$rules" "ip daddr 10.1.2.3 udp dport 3128 accept"
    assert_contains "$rules" "ip6 daddr fd00::1 tcp dport 443 accept"
    assert_contains "$rules" "ip daddr 10.9.0.0/16 accept"
    # Accepts must come before the rejects, or they never match.
    local before="${rules%%reject*}"
    assert_contains "$before" "10.1.2.3 tcp dport 3128 accept" "allow rules must precede the blocks"
}

test_internet_config_variables_are_honoured() {
    stub_net_tools
    cat > cfg.sh <<'CFG'
NET_MODE=internet
NET_ALLOW+=(192.168.7.7)
NET_BLOCK+=(203.0.113.0/24)
NET_BLOCK_LOCAL_SUBNETS=false
NET_DNS_FORWARD=
CFG
    AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash
    local rules
    rules="$(nft_rules)"
    assert_contains "$rules" "ip daddr 192.168.7.7 accept"
    assert_contains "$rules" "ip daddr 203.0.113.0/24 reject"
    assert_not_contains "$rules" "dport 53" "no DNS forwarder when NET_DNS_FORWARD is empty"
    assert_not_contains "$output" "--ro-bind-data" "host resolv.conf must stay when not forwarding"
}

test_command_line_overrides_configured_mode() {
    cat > cfg.sh <<'CFG'
NET_MODE=internet
CFG
    AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash --net host
    assert_status 0 "$status"
    assert_not_contains "$output" "pasta"
}

test_dns_goes_to_the_forwarder() {
    stub_net_tools
    dry_run bash --net internet
    assert_contains "$output" "--dns-forward 169.254.1.53"
    assert_contains "$output" "--ro-bind-data 9"
    assert_contains "$(nft_rules)" "ip daddr 169.254.1.53 udp dport 53 accept"
}

test_invalid_allow_entries_are_rejected() {
    stub_net_tools
    local bad
    for bad in 'foo' '10.0.0.1;flush ruleset' '10.0.0.1:http' '[fd00::1]:x'; do
        run_ai bash --dry-run --net internet --net-allow "$bad"
        [[ "$status" -ne 0 ]] || fail "'$bad' must be rejected"
    done
}

test_port_ranges_are_passed_to_nft() {
    stub_net_tools
    cat > cfg.sh <<'CFG'
NET_ALLOW+=(10.0.0.5:1024-65535 '[fd00::5]:8000-8099' 10.0.0.6:080-080 '[::ffff:10.0.0.7]:22' fd00::/8)
NET_BLOCK+=(203.0.113.10:1-1023)
CFG
    AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash --net internet
    local rules
    rules="$(nft_rules)"
    assert_contains "$rules" "ip daddr 10.0.0.5 tcp dport 1024-65535 accept"
    assert_contains "$rules" "ip daddr 10.0.0.5 udp dport 1024-65535 accept"
    assert_contains "$rules" "ip6 daddr fd00::5 tcp dport 8000-8099 accept"
    assert_contains "$rules" "ip daddr 203.0.113.10 tcp dport 1-1023 reject"
    assert_contains "$rules" "ip6 daddr ::ffff:10.0.0.7 tcp dport 22 accept"
    assert_contains "$rules" "ip6 daddr fd00::/8 accept"
    # A one-port range collapses to the port; leading zeros are decimal.
    assert_contains "$rules" "ip daddr 10.0.0.6 tcp dport 80 accept"
}

test_invalid_ports_are_rejected() {
    stub_net_tools
    local bad
    for bad in '10.0.0.1:0' '10.0.0.1:65536' '10.0.0.1:99999' '10.0.0.1:2000-1000' \
        '10.0.0.1:1-' '10.0.0.1:-5' '10.0.0.1:1-2-3' '10.0.0.1:123456' \
        '10.0.0.1:1:2' '[fd00::1]:0-10'; do
        run_ai bash --dry-run --net internet --net-allow "$bad"
        [[ "$status" -ne 0 ]] || fail "'$bad' must be rejected"
    done
}

test_none_is_no_network_whatever_net_allow_holds() {
    # An explicit --net none / --no-net must never open anything, not even
    # destinations a config allows for another mode.
    printf 'NET_MODE=internet\nNET_ALLOW+=(10.0.0.5:3128)\nNET_HOST_PORTS+=(13306)\n' > cfg.sh
    for opts in "--net none" "--no-net" "--net none --net-allow 10.0.0.6 --net-host-port 5432"; do
        # shellcheck disable=SC2086  # opts carries several options
        AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash $opts
        assert_status 0 "$status"
        assert_not_contains "$output" "pasta" "$opts"
        assert_not_contains "$output" "--share-net" "$opts"
    done
}

test_allowlist() {
    stub_net_tools
    dry_run bash --net allowlist --net-allow 10.0.0.5:3128 --net-allow '[fd00::5]:443'
    assert_status 0 "$status"
    [[ "$output" == pasta\ * ]] || fail "command must start with pasta: ${output:0:80}"
    assert_contains "$output" "-t none -u none -T none -U none"
    assert_contains "$output" "--unshare-user --uid $(id -u) --gid $(id -g)"
    assert_contains "$output" "--cap-drop ALL"
    local rules
    rules="$(nft_rules)"
    assert_contains "$rules" "ip daddr 10.0.0.5 tcp dport 3128 accept"
    assert_contains "$rules" "ip6 daddr fd00::5 tcp dport 443 accept"
    # Everything else is rejected, and the catch-all comes after the accepts.
    local last
    last="$(grep -v '^[[:space:]]*}' <<<"$rules" | tail -n1)"
    assert_eq "$(echo $last)" "reject with icmpx admin-prohibited" "catch-all reject must be last"
    # No block list (it would be redundant) and no DNS.
    assert_not_contains "$rules" "10.0.0.0/8"
    assert_not_contains "$rules" "dport 53"
    assert_not_contains "$output" "--dns-forward"
    assert_not_contains "$output" "--ro-bind-data"
}

test_allowlist_with_host_port_only() {
    stub_net_tools
    dry_run bash --net allowlist --net-host-port 13306
    assert_status 0 "$status"
    assert_contains "$output" "-T 13306 -U 13306"
    assert_contains "$(nft_rules)" "reject with icmpx admin-prohibited"
}

test_allowlist_from_config() {
    stub_net_tools
    cat > cfg.sh <<'CFG'
NET_MODE=allowlist
NET_ALLOW+=(192.168.7.7)
CFG
    AI_BWRAP_CONFIG="$PWD/cfg.sh" dry_run bash
    assert_contains "$(nft_rules)" "ip daddr 192.168.7.7 accept"
}

test_allowlist_without_destinations_is_refused() {
    # It would allow nothing: that is --net none, so say so.
    stub_net_tools
    run_ai bash --dry-run --net allowlist
    [[ "$status" -ne 0 ]] || fail "an empty allowlist must be refused"
    assert_contains "$output" "use --net none"
}

test_internet_has_no_catch_all_reject() {
    stub_net_tools
    dry_run bash --net internet
    local last
    last="$(grep -v '^[[:space:]]*}' <<<"$(nft_rules)" | tail -n1)"
    [[ "$(echo $last)" != "reject with icmpx admin-prohibited" ]] || fail "internet must not reject everything"
}
