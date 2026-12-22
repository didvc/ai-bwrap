# --mask and MASK_PATHS: paths in the working directory replaced with empty,
# read-only stand-ins. What the agent sees is in 60-confinement; this checks
# the mounts.

requires none

test_masked_file_gets_an_empty_read_only_file() {
    printf 'SECRET=1\n' > .env
    dry_run bash --mask .env
    assert_contains "$output" "--ro-bind $AI_BWRAP_CACHE/mask-empty $PWD/.env"
}

test_masked_directory_gets_an_empty_read_only_tmpfs() {
    mkdir secrets
    dry_run bash --mask secrets
    assert_contains "$output" "--tmpfs $PWD/secrets --remount-ro $PWD/secrets"
}

test_mask_globs_span_directories_and_dotfiles() {
    mkdir -p a/b
    touch a/b/key.pem .hidden.pem a/b/keep.txt
    dry_run bash --mask '**/*.pem'
    assert_contains "$output" "$AI_BWRAP_CACHE/mask-empty $PWD/a/b/key.pem" "** must span directories"
    assert_contains "$output" "$AI_BWRAP_CACHE/mask-empty $PWD/.hidden.pem" "* must match dotfiles"
    assert_not_contains "$output" "keep.txt" "only matches may be masked"
}

test_mask_works_in_a_directory_with_spaces() {
    mkdir 'my project' && cd 'my project'
    touch .env
    dry_run bash --mask .env
    assert_contains "$output" "my\\ project/.env" "a space in the path must not split it"
}

test_mask_that_matches_nothing_is_skipped() {
    dry_run bash --mask .env --mask 'nothing-*'
    assert_status 0 "$status" "$output"
    assert_not_contains "$output" "mask-empty" "nothing to mask, nothing mounted"
}

test_masks_come_after_the_working_directory() {
    # Otherwise the working directory bind would cover them.
    touch .env
    dry_run bash --mask .env
    local before="${output%%mask-empty*}"
    assert_contains "$before" "--bind $PWD $PWD" "masks must be mounted on top"
}

test_masks_come_from_the_config_too() {
    export AI_BWRAP_CONFIG="$PWD/user.sh"
    printf 'MASK_PATHS+=(.env)\n' > "$AI_BWRAP_CONFIG"
    touch .env
    dry_run bash
    assert_contains "$output" "mask-empty $PWD/.env" "MASK_PATHS must apply"
}

test_mask_needs_a_value() {
    run_ai bash --mask
    [[ "$status" -ne 0 ]] || fail "--mask with no value must fail"
    run_ai bash --dry-run --mask ''
    [[ "$status" -ne 0 ]] || fail "an empty --mask would mask the whole working directory"
}

test_mask_does_not_follow_a_symlink_planted_at_its_empty_file() {
    # An agent may be able to write to the cache directory. Masking must
    # neither truncate what a symlink there points at nor bind it.
    printf 'keep\n' > victim
    printf 'SECRET=1\n' > .env
    rm -f "$AI_BWRAP_CACHE/mask-empty"
    ln -s "$PWD/victim" "$AI_BWRAP_CACHE/mask-empty"
    dry_run bash --mask .env
    assert_eq "keep" "$(cat victim)" "the symlink's target must be untouched"
    [[ -f "$AI_BWRAP_CACHE/mask-empty" && ! -L "$AI_BWRAP_CACHE/mask-empty" ]] ||
        fail "the symlink must be replaced with an empty file"
}
