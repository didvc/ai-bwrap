# ai-bwrap

Run AI coding agents inside a [bubblewrap](https://github.com/containers/bubblewrap) sandbox. One wrapper, any agent.

[![CI](https://github.com/didvc/ai-bwrap/actions/workflows/ci.yml/badge.svg)](https://github.com/didvc/ai-bwrap/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Shell](https://img.shields.io/badge/shell-bash-1f425f.svg)](ai-bwrap)
[![Platform: Linux](https://img.shields.io/badge/platform-linux-blue.svg)](#requirements)

`ai-bwrap` launches an AI coding agent (Claude Code, opencode, Grok, Antigravity, or a plain shell) inside a `bwrap` namespace. The agent gets read-write access only to your current working directory; the rest of `$HOME` stays hidden. Just the config, cache, and state directories an agent actually needs are passed through.

Agents are declared as small shell functions, so the registry is extensible without touching the wrapper.

![ai-bwrap --help](assets/screenshots/help.png)

## Why

AI coding agents run shell commands, edit files, and fetch from the network on your behalf. Run directly, they can read anything you can: `~/.ssh`, `~/.aws`, browser profiles, every other project on disk. `ai-bwrap` confines them to the directory you're actually working in, while still passing through the toolchains and credentials they legitimately need (git, `gh`, Node/NVM, Cargo, …).

![What the sandbox blocks vs. passes through](assets/screenshots/isolation.png)

## Requirements

- Linux
- [`bwrap`](https://github.com/containers/bubblewrap) (bubblewrap):
  ```sh
  sudo apt install bubblewrap     # Debian/Ubuntu
  sudo pacman -S bubblewrap       # Arch
  sudo dnf install bubblewrap     # Fedora
  sudo zypper install bubblewrap  # openSUSE
  ```
- The agent you want to run (`claude`, `opencode`, `grok`, `agy`, …) on your `$PATH`.

## Installation

```sh
cp ai-bwrap ~/.local/bin/ai-bwrap
chmod +x ~/.local/bin/ai-bwrap
```

## Usage

```sh
ai-bwrap <agent> [options] [-- agent args...]
```

Built-in agents: `agy`, `claude`, `opencode`, `opencode2` (experimental, see [OpenCode 2](#opencode-2)), `grok`, `bash` (aliases: `cc` → claude, `oc` → opencode, `oc2` → opencode2).

```sh
cd /path/to/your/project

ai-bwrap claude                       # Claude Code, confined to this directory
ai-bwrap oc --model anthropic/claude-sonnet-4-5   # opencode, flags passed through
ai-bwrap grok                         # Grok CLI
ai-bwrap agy                          # Google Antigravity CLI
ai-bwrap bash                         # a shell inside the sandbox, to inspect it
```

Anything after the agent name that `ai-bwrap` doesn't recognize is passed straight to the agent. Use `--` to end option parsing explicitly.

### Options

| Option | Description |
|---|---|
| `--branch [dir]` | Copy the current directory to a throwaway branch and run there instead. Without `[dir]`, a timestamped sibling directory is created. Your original tree is never touched. |
| `--git-rw` | Allow writes to git metadata (`.git`): commit, stash, switch branches. By default `.git` is mounted read-only. The hooks directory stays read-only even so, see [Git](#git). Combines with `--overlay`, see below. |
| `--overlay` | Run the agent on a private copy-on-write view of the working directory (kernel overlayfs). When the agent exits you see a summary of what changed and are asked whether to write it back to the real directory; answering no leaves your tree untouched and discards the changes. Only the working directory is overlayed, an agent's own config/cache dirs are bound directly and their changes always persist. Git metadata follows `--git-rw`: by default `.git` stays a read-only mount on top of the overlay, with `--git-rw` it is overlayed too, so commits are written back (or discarded) along with the worktree changes. Mutually exclusive with `--branch`. Needs bubblewrap 0.11+ and the `attr` package. |
| `--bind DIR` | Extra read-write bind mount (repeatable). |
| `--ro-bind DIR` | Extra read-only bind mount (repeatable). |
| `--dev-bind PATH` | Extra bind mount that keeps device access, for a device node or directory such as `/dev/dri` (repeatable). A device passed with `--bind` is visible in the sandbox but cannot be opened. |
| `--env KEY=VALUE` | Set an environment variable in the sandbox (repeatable). |
| `--env NAME` | Pass the host's variable `NAME` into the sandbox, if it is set; a glob such as `'AWS_*'` works too (repeatable). See [Environment](#environment). |
| `--mask PATH` | Replace `PATH` with an empty, read-only file or directory, to hide secrets such as `.env` (repeatable). Relative to the working directory; a glob such as `'.env.*'` or `'**/*.pem'` works too. See [Masking secrets](#masking-secrets-in-the-project). |
| `--net MODE` | Network access: `host` (default, the host's network as is), `internet` (public internet only, local networks and the host blocked, see [Network](#network)), `allowlist` (only the listed destinations, see [Allowlist](#allowlist---net-allowlist)) or `none` (no network at all). |
| `--net-allow ADDR` | With `--net internet`: let one private destination through anyway; with `--net allowlist`: a destination that is reachable at all (repeatable). `IP[/LEN][:PORT]`, IPv6 with a port as `[IP]:PORT`; `PORT` may be a range, `LOW-HIGH`. |
| `--net-host-port PORT` | With `--net internet` or `allowlist`: forward `PORT` on the sandbox's localhost to the same port on the host's localhost, TCP and UDP (repeatable; `LOW-HIGH` for a range). For a service listening only on the host's `127.0.0.1`, e.g. a database in a local container. |
| `--no-net` | Same as `--net none`. |
| `--dry-run` | Print the `bwrap` command that would run, then exit. |
| `--list` | List available agents. |
| `-h`, `--help` | Show help. |

## What the sandbox blocks

| Resource | Behavior |
|---|---|
| Files outside `$PWD` | Not visible (no bind) |
| `~/.ssh`, `~/.aws`, secrets, other projects | Not mounted |
| `$HOME` (other than passed-through dirs) | Empty virtual dir |
| Environment variables (tokens and keys in your shell) | Not passed, except the ones in `ENV_PASS`, see [Environment](#environment) |
| Secrets inside the project (`.env`, keys) | Readable, unless masked with `--mask` |
| Physical block devices (`/dev/sda`, …) | Not present |
| Other host devices (GPUs, USB, …) | Not present, unless passed with `--dev-bind` |
| DNS / `/etc/resolv.conf` | Readable; where it symlinks into `/run`, that directory is bound read-only when networking is shared |
| Host processes (other PIDs) | Isolated PID namespace |
| `sudo` / privilege escalation | Blocked, no setuid in the namespace |

## What is passed through

Common to every agent (read-only unless noted): `$PWD` (read-write), `$PWD/.git` (read-only, unless `--git-rw`), `~/.gitconfig`, `~/.config/gh`, `~/.npmrc`, `$NVM_DIR`, `~/.pyenv`, `~/.local/bin`, `~/.cargo/bin`, `~/.cargo/config.toml`, `~/.rustup`, `~/.bun/bin`, `~/.bun/install/global`, `/usr`, `/etc`.

The caches `~/.cache`, `~/.npm`, `~/.cargo/registry`, `~/.cargo/git` and `~/.bun/install/cache` are writable, but they are the sandbox's own, not yours, see [Caches](#caches).

Each agent additionally passes through its own config and state (e.g. `~/.claude`, `~/.config/opencode`, `~/.grok`, `~/.gemini/antigravity-cli`) and the environment variables it needs. See the agent functions in [`ai-bwrap`](ai-bwrap) for the exact list.

### Environment

The sandbox does not get your shell's environment, only the variables named in `ENV_PASS`: terminal, locale, proxy and CA certificate settings, toolchain paths, git author and committer, plus what the agent adds: `ANTHROPIC_*` and `CLAUDE_*` for `claude` (and `bash`), `OPENCODE_*` for the OpenCode agents, `GROK_*` and `XAI_*` for `grok`, `AGY_*` and `GEMINI_*` for `agy`. Tokens and keys in your shell (`GITHUB_TOKEN`, `AWS_SECRET_ACCESS_KEY`, other providers' API keys, ...) stay outside. `ai-bwrap <agent> --dry-run` lists the names that pass.

Pass more with `--env NAME`, or in the config:

```sh
ENV_PASS+=( OPENROUTER_API_KEY 'AWS_*' )
ENV_PASS+=( '*' )     # everything, as before
```

Values passed this way never appear on a command line, where other users of the machine could read them with `ps`; `--env KEY=VALUE` does put its value on bwrap's command line. For Claude Code, settings can also go into the `"env"` block of `~/.claude/settings.json`, which is inside the sandbox. OpenCode keeps provider keys from `opencode auth login` in `~/.local/share/opencode`, which is passed through; a provider key that only lives in your shell needs `--env` or `ENV_PASS`.

### Caches

`~/.cache`, `~/.npm`, `~/.cargo/registry`, `~/.cargo/git` and `~/.bun/install/cache` in the sandbox are directories under `$AI_BWRAP_CACHE` (default `~/.cache/ai-bwrap`), shared by all sandboxes but not with the host. A cache the host builds from must not be writable from the sandbox: cargo builds the sources it once unpacked into `~/.cargo/registry/src` without checking them again, and `npx` runs what it finds in `~/.npm/_npx`. The first build in the sandbox downloads its dependencies once more.

For the same reason `~/.cargo/bin`, `~/.bun/bin` and `~/.local/bin`, which are on your `PATH`, are read-only: `cargo install` or `bun add -g` do not work in the sandbox. Of `~/.cargo` only the binaries and the config come through, not `credentials.toml`. The OpenCode cache `~/.cache/opencode`, where OpenCode installs provider packages and plugins it then runs, is the sandbox's own too. More caches can be added in the config: `JAIL_CACHE_DIRS+=( go/pkg/mod .m2/repository )` (paths relative to `$HOME`).

### Masking secrets in the project

The working directory is readable in full, `.env` files and keys included. `--mask` hides them:

```sh
ai-bwrap claude --mask .env --mask '.env.*' --mask secrets --mask '**/*.pem'
# or, for every run, in the config:
MASK_PATHS+=( .env '.env.*' '**/*.pem' )
```

A masked file is an empty read-only file in the sandbox, a masked directory an empty read-only directory; the agent sees that they exist, but not what is in them. Paths are relative to the working directory (absolute paths work too) and are bash globs, where `**` spans directories and `*` matches dotfiles. Quote them, so the shell does not expand them first. `**` walks the whole tree, `node_modules` included, which can take a moment. `--dry-run` shows what is masked.

Limits:

- Only what exists when the sandbox starts is masked. A file created later, by you or by the agent, is not. Create the file first (an empty `.env` is enough) if you want it covered.
- A mask covers the file the path names at start. If a program on the host replaces the file while the agent runs (many editors save by writing a temporary file and renaming it over the old one), the agent sees the new file. Mask the directory instead to cover what changes inside it.
- A file tracked by git is still readable from the history (`git show HEAD:.env`).

## OpenCode 2

OpenCode 2.x works differently from 1.x: tools (shell, file edits) no longer run in the program you start, but in a server process. By default every OpenCode client finds and connects to one shared background service per user (registered in `~/.local/state/opencode/service.json`, listening on `127.0.0.1:49374`). A sandboxed client that reached a service running outside the sandbox would run every tool there, unsandboxed, with no sign of it.

The experimental `opencode2` agent (alias `oc2`) prevents that:

- it starts OpenCode with `--standalone`, so the client runs a private server inside the sandbox, which dies with it;
- `~/.local/state/opencode` is an empty tmpfs in the sandbox, so it neither finds the host's service nor registers its own private one where host clients or other sandboxes would pick it up. Anything else V2 keeps there is gone after each run too (under `opencode`, V1, the directory is kept);
- no server password from the host's environment reaches the sandbox; the private server gets a random one from OpenCode itself on every start.

```sh
ai-bwrap oc2 --net internet           # recommended: also cuts off the host's service port
OPENCODE2_BIN=~/.opencode2/bin/opencode ai-bwrap oc2   # a V2 binary installed next to V1
```

The OpenCode installer puts either version into `~/.opencode`, so only one fits there. To keep both, install V2 elsewhere, e.g. in `~/.opencode2`, and point `OPENCODE2_BIN` at its binary. Only that file is bound into the sandbox, so it must be self-contained, as the installer's binary is; for one that needs files next to it, also bind its directory with `--ro-bind`.

Both versions install the command `opencode`, so `opencode` and `opencode2` ask the binary for its version and refuse the wrong one: running V2 the V1 way would be exactly the escape described above. The version is checked inside a throwaway sandbox that sees what the agent's sandbox will see, read-only and without network, so the binary never runs with more access than in the sandbox; one installed where the sandbox cannot see it is reported right away (bind its directory with `--ro-bind`). If the binary reports no version, as a development build may, `opencode` warns and takes it for 1.x, while `opencode2` refuses it. Config and sessions (`~/.config/opencode`, `~/.local/share/opencode`) are shared between the two agents and with OpenCode on the host; the cache `~/.cache/opencode` is shared between the two agents, but it is the sandbox's own, see [Caches](#caches).

## Custom agents

An agent is just a function named `agent_<name>` that declares its binds and the command to run. Define your own in `~/.config/ai-bwrap/config.sh` (override with `$AI_BWRAP_CONFIG`), no need to edit the wrapper:

```sh
# ~/.config/ai-bwrap/config.sh
agent_aider() {
    AGENT_BINDS+=( --bind-try "$HOME/.aider" "$HOME/.aider" )
    ENV_PASS+=( 'AIDER_*' OPENAI_API_KEY )
    EXEC_CMD=("$(require_cmd aider)")
}

# Extend the binds shared by all agents:
EXTRA_RO_BINDS+=( "$HOME/reference-repos" )

# Set extra environment variables shared by all agents:
EXTRA_ENV_VARS+=( 'FOO=bar' 'API_BASE=https://example.com' )

# Warning: GPU access widens the attack surface for a malicious agent, as the
# GPU's kernel driver becomes reachable from the sandbox (see Security notes).
# Let agents use the GPU (here: AMD with ROCm). The device nodes need a device
# bind; the driver also reads /sys, and the toolchain lives in /opt/rocm:
EXTRA_DEV_BINDS+=( /dev/kfd /dev/dri )
EXTRA_RO_BINDS+=( /sys /opt/rocm )

# Or NVIDIA with CUDA. /dev/nvidia-uvm only exists once the nvidia_uvm module
# is loaded (e.g. `nvidia-modprobe -u -c0`). libcuda only checks the modules
# in /sys, so the whole of /sys is not needed:
EXTRA_DEV_BINDS+=( /dev/nvidiactl /dev/nvidia0 /dev/nvidia-uvm )
EXTRA_RO_BINDS+=( /sys/module/nvidia /sys/module/nvidia_uvm )
```

The same file can append to `EXTRA_BINDS` (read-write), `EXTRA_RO_BINDS` (read-only), `EXTRA_DEV_BINDS` (devices), `EXTRA_ENV_VARS` (`KEY=VALUE` pairs, or a `NAME` to pass), `ENV_PASS` (host variables to pass, see [Environment](#environment)), `MASK_PATHS` (see [Masking secrets](#masking-secrets-in-the-project)) and `JAIL_CACHE_DIRS` (see [Caches](#caches)). An agent function appends to `AGENT_BINDS` and `ENV_PASS`. `ai-bwrap --list` shows custom agents alongside the built-ins.

## Network

By default the agent shares your network as is, which includes your LAN, VPN-reachable hosts and services listening on the host. `--net internet` keeps the public internet but cuts off everything local:

```sh
ai-bwrap claude --net internet
```

The sandbox gets its own network namespace, connected to the outside through [pasta](https://passt.top) (user-mode networking, no root needed), with an nftables filter installed in it before the agent starts. The agent runs without capabilities in a nested user namespace, so it cannot remove the filter. Blocked:

- private, link-local, CGNAT, multicast and reserved ranges (`NET_BLOCK`), IPv4 and IPv6,
- every subnet the host is directly attached to, which also covers LANs using public addresses and IPv6 LANs,
- the host itself, including its `localhost` (pasta runs with no port forwarding in either direction).

DNS keeps working: the sandbox's `resolv.conf` points at a pasta forwarder that relays queries to the host's own resolver, so resolvers on the LAN or `systemd-resolved` work without exceptions. Internal names still resolve; connecting to them fails.

Needs `pasta`, `nft` and `ip`:

```sh
sudo apt install passt nftables iproute2   # Debian/Ubuntu
sudo pacman -S passt nftables iproute2     # Arch
sudo dnf install passt nftables iproute    # Fedora
```

To make it the default and allow selected internal hosts (a proxy, a package mirror), use the config file:

```sh
# ~/.config/ai-bwrap/config.sh
NET_MODE=internet
NET_ALLOW+=( 10.0.0.5:3128 '[fd00::5]:443' 10.20.0.0/24 )
NET_BLOCK+=( 203.0.113.0/24 )       # e.g. a public range that is internal for you
NET_ALLOW+=( 10.0.0.6:8000-8099 )   # a port range: LOW-HIGH, both ends included
```

`--net host` or `--no-net` on the command line override `NET_MODE`. An allowed address is open to anything on the given port (or all ports), so keep `NET_ALLOW` narrow.

The host's own localhost is not reachable through `NET_ALLOW`: `127.0.0.1` inside the sandbox is the sandbox's own loopback. To reach a service on the host's localhost, such as a database container published on `127.0.0.1:13306`, forward just that port:

```sh
ai-bwrap claude --net internet --net-host-port 13306
# or in the config:
NET_HOST_PORTS+=( 13306 )
```

Inside the sandbox, connect to `127.0.0.1:13306`. Use the address, not `localhost`: MySQL and MariaDB clients, for example, take `localhost` to mean their Unix socket. Every other port on the host stays closed.

### Allowlist: `--net allowlist`

`--net allowlist` is the same pasta + nftables setup as `--net internet`, but only the destinations in `NET_ALLOW` / `--net-allow` and `NET_HOST_PORTS` / `--net-host-port` are reachable; everything else is rejected, the public internet included. It needs at least one of them.

```sh
ai-bwrap claude --net allowlist --net-allow 10.0.0.5:3128 --env HTTPS_PROXY=http://10.0.0.5:3128
ai-bwrap opencode --net allowlist --net-host-port 11434   # only a local LLM (Ollama) on the host
```

There is no DNS in this mode (a resolver would be a way out to anywhere), so allowed hosts are reached by address; a proxy resolves names on the agent's behalf.

`--net none` (`--no-net`) always means no network at all, whatever `NET_ALLOW` holds. That cuts the agent off from its model too, a local one on the host's localhost included, so it is mostly useful with the `bash` agent and offline tools; give an agent its model with `--net allowlist` instead.

## Git

`.git` is read-only by default: the agent can edit files, but not commit, stash or switch branches, and `git checkout .` keeps working as a way back. `--git-rw` makes it writable.

Either way some paths stay read-only, wherever the agent could write them otherwise: the hooks directory (also where `core.hooksPath` points into the project, as with husky), and `.git` itself where it is a file (a linked worktree's pointer to its git dir). Git runs hooks when you next commit on the host, outside the sandbox.

With `--git-rw` this stops an agent from installing hooks by accident (`pre-commit install`), but it is no barrier against an agent set on escaping. The repository's `config` stays writable, since `git remote add`, `git push -u` and `git switch` to a remote branch write to it, and it can name commands of its own (`core.fsmonitor`) or another hooks directory (`core.hooksPath`), which git then uses on the host. Without `--git-rw` that is not possible, but in any mode the agent can create a `.git` of its own in a subdirectory, which git uses when you run it there. And hooks that call project scripts (`npm test`, `make`) run whatever the agent wrote into them. Use `--overlay --git-rw` to review changes to `.git` before they are written back.

## Checking what runs sandboxed

To see which AI agents are running and whether each one is sandboxed, run `scripts/check-sandboxed.py` in a normal terminal on the host. It looks for Claude Code, OpenCode, Codex, Gemini, Grok, Aider and other known agents (the `AGENTS` list in the script), lists every match with its network (own or the host's) and the sandbox it belongs to, for OpenCode also its kind (client, private server, shared service), and exits with status 1 if any of them runs outside a sandbox. Pass names to check only those, e.g. `scripts/check-sandboxed.py opencode`. It finds agents by name only, so it can miss one started in an unusual way or installed under another name; `scripts/check-sandboxed.py --help` lists the cases.

## Security notes

`bwrap` uses Linux namespaces, the host kernel is shared. This is stronger isolation than running an agent directly, and lighter than a VM. For everyday development it's a practical tradeoff, but be aware:

- The host kernel is shared; a kernel-level exploit could escape the sandbox.
- Anything explicitly bind-mounted is reachable by the agent, so keep the passthrough list minimal.
- A device passed with `--dev-bind` is talked to directly, driver and all: the agent can use it as freely as you can. Pass single devices rather than all of `/dev`. For a GPU this puts the vendor's kernel driver within the agent's reach, so keep it up to date. If the same GPU drives your display, a runaway job can freeze the desktop.
- Do not pass `/var/run/docker.sock` through. Access to the Docker socket is equivalent to root on the host, so it removes the sandbox rather than extending it. If an agent needs Docker, run a filtering proxy in front of the socket and point `DOCKER_HOST` at the proxy.
- Whatever the agent writes, you may run later, outside the sandbox: the project's build scripts, tests and package scripts, and the agent's own state, such as hooks in `~/.claude/settings.json` (run by Claude Code on the host too) or plugins in `~/.config/opencode`. Review what an agent changed before you run it, `--overlay` helps.
- Agents run with their own default permission behaviour; `ai-bwrap` adds no flags of its own. If you consider the sandbox boundary sufficient and want to skip in-app prompts, pass the agent's own flag, e.g. `ai-bwrap claude -- --dangerously-skip-permissions`.

See [SECURITY.md](SECURITY.md) for the vulnerability reporting process.

## Acknowledgements

Builds on [`opencode-bwrap`](https://github.com/didvc/opencode-bwrap) and the [bubblewrap](https://github.com/containers/bubblewrap) project.

## Contributing

Contributions welcome, see [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

[MIT](LICENSE)


<!-- BEGIN gh-mutual-linking -->

---

### Related projects

- [claude-chrome-multi-instance-warn](https://github.com/didvc/claude-chrome-multi-instance-warn), Claude Code plugin: warns once per session when a tool payload is about to launch another browser (Chrome/Playwright/Puppeteer/CDP) or fan work…
- [claude-email-leak-notice](https://github.com/didvc/claude-email-leak-notice), Claude Code plugin: warns once per session when a personal email address appears in a tool payload, so it does not end up in a commit or a pushed…
- [agent.txtar](https://github.com/didvc/agent.txtar), Portable text block for giving structured context to AI agents, embed anywhere, parse anywhere
<!-- END gh-mutual-linking -->
