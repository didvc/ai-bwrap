# Changelog

All notable changes to this project are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `--mask PATH` / `MASK_PATHS`: replace files or directories in the working
  directory with empty, read-only stand-ins, to hide secrets such as `.env`.
  Bash globs (`'.env.*'`, `'**/*.pem'`); only paths that exist at start are
  masked.
- `--env NAME` (without `=VALUE`) passes the host's variable `NAME`, or every
  variable matching a glob, into the sandbox; so does `ENV_PASS` in the
  config. The value never goes on a command line.
- `JAIL_CACHE_DIRS` and `$AI_BWRAP_CACHE`, see "Changed" below.
- `--net internet`: public internet only. The sandbox gets its own network
  namespace behind pasta (package `passt`) with an nftables filter that blocks
  private, link-local, CGNAT, multicast and reserved ranges, every subnet the
  host is attached to, and the host itself. DNS goes through a pasta forwarder
  to the host's resolver. Exceptions via `--net-allow` / `NET_ALLOW`, extra
  blocks via `NET_BLOCK`, default mode via `NET_MODE` in the config.
  `--net host` (default) and `--net none` (= `--no-net`) name the other modes.
  Entries may name a port or a port range (`IP:LOW-HIGH`).
- `--net-host-port PORT` / `NET_HOST_PORTS`: with `--net internet` (or
  `allowlist`), forward single ports (or ranges) from the sandbox's localhost
  to the host's, e.g. for a database container published on the host's
  `127.0.0.1`.
- `--net allowlist`: only the `NET_ALLOW` / `NET_HOST_PORTS` destinations are
  reachable, no DNS (needs pasta and nft). `--net none` stays no network at
  all.
- `opencode2` agent (alias `oc2`, experimental) for OpenCode 2.x: runs with
  `--standalone` (a private server inside the sandbox) and a private state
  dir, so it neither uses nor registers in the host's shared OpenCode
  service; server passwords from the host's environment are dropped.
  `OPENCODE2_BIN` selects a V2 binary installed next to V1. `opencode` and
  `opencode2` check the binary's major version (in a throwaway sandbox) and
  refuse the wrong one; `opencode` only warns if the binary reports none.
- `scripts/check-sandboxed.py`: lists running AI agent processes (Claude
  Code, OpenCode, Codex, Gemini, ...) and whether each one runs in a
  sandbox; exit status 1 if any does not.
- Multi-agent sandbox wrapper with built-in agents: `claude`, `opencode`,
  `grok`, and `bash` (aliases `cc`, `oc`).
- Extensible agent registry — define `agent_<name>` functions in
  `~/.config/ai-bwrap/config.sh` without editing the wrapper.
- CLI options: `--branch`, `--overlay`, `--git-rw`, `--bind`, `--ro-bind`,
  `--no-net`, `--dry-run`, `--list`, `--help`.
- `--dev-bind PATH` and the `EXTRA_DEV_BINDS` config hook pass a host device
  into the sandbox, e.g. a GPU (`/dev/dri`). A device bound with `--bind` is
  mounted `nodev`: it shows up in the sandbox but cannot be opened.
- `--overlay` runs the agent on a private copy-on-write view of the working
  directory (kernel overlayfs). On exit you get a summary of what changed and
  are asked whether to write it back; declining leaves your tree untouched.
  Where `--branch` copies the tree up front and leaves you to merge, `--overlay`
  records only the changes and merges them back on one keypress — the two are
  mutually exclusive. Scratch layers live under `$AI_BWRAP_OVERLAY_BASE`
  (default `~/.local/share/ai-bwrap`), which must be on a real filesystem with
  user xattr support. Requires bubblewrap 0.11+ and the `attr` package
  (`getfattr`/`setfattr`); the wrapper refuses to start `--overlay` without
  them rather than write back a changeset it cannot read correctly.
- `EXTRA_BINDS` / `EXTRA_RO_BINDS` config hooks for shared passthrough mounts.
- `agy` agent (Google Antigravity CLI). Its login token is stored in a file under
  `~/.gemini/antigravity-cli`, since the host keyring is not reachable.
- `scripts/screenshots.sh` to regenerate README images with `freeze`.

### Fixed

- With the working directory reached through a symlink, `.git` was writable
  in the sandbox despite being "read-only": the read-only bind went to the
  resolved path, not to the one the agent uses. It now lands under the
  working directory's own path.
- In a linked worktree, `.git` is a file that names the git dir, and it was
  writable: rewritten, it would point git on the host at a git dir of the
  agent's choosing. It is read-only now.
- Name resolution inside the sandbox on systems where `/etc/resolv.conf` is a
  symlink into `/run` (systemd-resolved, NetworkManager). `/run` is a private
  tmpfs in the sandbox, so the symlink dangled and the agent saw no nameserver
  at all; the symptom looked like the sandbox having no network rather than no
  DNS. The directory the symlink points at is now bind-mounted read-only
  whenever networking is shared.

### Changed

- The hooks directory, also where `core.hooksPath` points into the project,
  stays read-only under `--git-rw`. This stops hooks being installed by
  accident, but is no barrier against an agent set on escaping: the
  repository's `config` is writable, as many git commands need it to be. The
  README's "Git" section lists the limits.
- The sandbox no longer inherits the whole environment, only the variables
  named in `ENV_PASS`: terminal, locale, proxy and CA settings, toolchain
  paths, git author/committer, plus the agent's own (`ANTHROPIC_*` and
  `CLAUDE_*` for claude, `OPENCODE_*` for opencode, `GROK_*` and `XAI_*` for
  grok, `AGY_*` and `GEMINI_*` for agy). Tokens and keys in your shell stay
  outside. Pass more with `--env NAME` or `ENV_PASS+=(...)`;
  `ENV_PASS+=('*')` restores the old behaviour. `--dry-run` lists the names
  that pass.
- `~/.cache`, `~/.npm`, `~/.cargo/registry`, `~/.cargo/git` and
  `~/.bun/install/cache` are the sandbox's own, under `$AI_BWRAP_CACHE`
  (default `~/.cache/ai-bwrap`), no longer the host's: a cache the host
  builds from or runs code from must not be writable from the sandbox. This
  includes OpenCode's `~/.cache/opencode`. `~/.cargo` is no longer bound
  read-write as a whole: only `~/.cargo/bin` and the cargo config come
  through, read-only, not `credentials.toml`. `~/.bun` likewise (`bin` and
  `install/global`), now for every agent rather than only `claude`, which
  also loses the host's `~/.cache`, and `agy` its `~/.cache/antigravity`.
  `~/.rustup` is bound read-only.
- `grok` gets `~/.local` read-only instead of read-write (`~/.local/bin` is
  on the host's PATH).
- Git metadata (`.git`) is mounted read-only by default — the agent can edit
  tracked files but not commit, stash, or switch branches. In linked worktrees
  and repo subdirectories, the repository's common git directory is mounted
  read-only as well. Pass `--git-rw` to restore writable git metadata. This
  works together with `--overlay`: by default `.git` stays a read-only mount on
  top of the union, while `--git-rw` makes it part of the overlayed tree, so
  commits are written back (or discarded) along with the worktree changes.

- The `claude` agent no longer runs with `--dangerously-skip-permissions`; it
  starts with Claude Code's own default permission mode. Pass the flag yourself
  if you want the old behaviour: `ai-bwrap claude -- --dangerously-skip-permissions`.

[Unreleased]: https://github.com/didvc/ai-bwrap
