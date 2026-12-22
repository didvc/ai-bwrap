#!/usr/bin/env python3
"""List running AI agent processes and whether each one runs in a sandbox.

Usage:
    scripts/check-sandboxed.py [NAME ...]

Without NAME it looks for every agent in AGENTS below (Claude Code,
OpenCode, Codex, Gemini, Grok, Aider, ...); with NAMEs only for those.
A process matches when its program is named NAME, or when an interpreter
(node, bun, python, sh, ...) runs a script named NAME, as npm installs do.

Agents are found by name only, so exit status 0 means that no process with
one of these names runs unsandboxed, not that no agent does. An agent binary
installed under another name is found only when that name is passed. Not
followed at all, even with NAME: modules (python -m aider), shell options
before the script (sh -e script), and interpreter options that take a value
(node --require x cli.js, deno run cli.ts). Matching more loosely would
report unrelated processes instead.

Run it in a normal terminal on the host, not inside a sandbox: from inside
one, only that sandbox's own processes are visible.

A process counts as sandboxed when it lives in a different PID namespace than
this script. bwrap gives every sandbox a PID namespace of its own, so a
process sharing ours runs directly on the host. The network column says
whether the process also has a network of its own (ai-bwrap --net internet
or none, say) or shares the host's (--net host). For OpenCode the kind
of process is shown too: client, private server (--standalone) or shared
service.

Exit status: 0 if every match is sandboxed (or nothing matched), 1 if at
least one match runs unsandboxed, 2 if some could not be inspected (another
user's processes) and none was found unsandboxed.

Output is coloured on a terminal; set NO_COLOR to turn that off.
"""

import os
import re
import sys

# Command names of AI coding agents. Extend as needed, or pass names.
AGENTS = [
    "claude",                       # Claude Code
    "opencode",                     # OpenCode (V1 and V2 alike)
    "codex",                        # OpenAI Codex CLI
    "gemini",                       # Gemini CLI
    "agy",                          # Google Antigravity CLI
    "grok",                         # Grok CLI
    "aider",
    "goose",
    "crush",
    "qwen",                         # Qwen Code
    "copilot",                      # GitHub Copilot CLI
    "cursor-agent",
    "amp",
    "kilocode", "kilo",
    "cline",
    "droid",                        # Factory
    "kimi",
]

# Programs that run a script named in their arguments: node /path/claude.
INTERPRETER = re.compile(r"(node|nodejs|bun|deno|python[0-9.]*|sh|bash|dash|zsh)")
# Their options that take inline code instead of a script: sh -c '...'.
INLINE_CODE = {"-c", "-e", "--eval", "-p", "--print", "-m"}


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read()
    except OSError:
        return None


def ns(pid, kind):
    try:
        return os.readlink(f"/proc/{pid}/ns/{kind}")
    except OSError:
        return None


def ppid(pid):
    stat = read(f"/proc/{pid}/stat")
    if not stat:
        return None
    # the command name in field 2 may contain spaces and parentheses; the
    # fields after it start behind the last ')'
    return int(stat.rsplit(b")", 1)[1].split()[1])


def comm(pid):
    data = read(f"/proc/{pid}/comm")
    return data.decode(errors="replace").strip() if data else "?"


def program(argv):
    """The name of what argv runs: the program, or the script an interpreter
    runs (None for inline code such as sh -c, or for no script at all)."""
    name = os.path.basename(argv[0])
    if not INTERPRETER.fullmatch(name):
        return name
    for arg in argv[1:]:
        if arg in INLINE_CODE:
            return None
        if not arg.startswith("-"):
            return os.path.basename(arg)
    return None


def kind(agent, argv):
    if not agent.startswith("opencode"):
        return ""
    args = argv[1:]
    if "serve" in args:
        if "--service" in args:
            return "shared service"
        if "--stdio" in args:
            return "private server"
        return "server"
    return "client"


def sandbox_root(pid):
    """The outermost bwrap above pid, as 'PID (cwd)', or None."""
    found = None
    while pid and pid > 1:
        if comm(pid) == "bwrap":
            found = pid
        pid = ppid(pid)
    if found is None:
        return None
    try:
        return f"bwrap {found}, started in {os.readlink(f'/proc/{found}/cwd')}"
    except OSError:
        return f"bwrap {found}"


# status -> (symbol, ANSI colour); the symbol carries the meaning without colour
MARKS = {
    "sandboxed": ("✔", "32"),        # check mark, green
    "NOT SANDBOXED": ("✘", "1;31"),  # cross, bold red
    "UNKNOWN": ("?", "33"),                # yellow
}


def painter():
    """A function that colours text, or leaves it alone when colour is off."""
    if sys.stdout.isatty() and not os.environ.get("NO_COLOR"):
        return lambda code, text: f"\033[{code}m{text}\033[0m"
    return lambda code, text: text


def main():
    names = sys.argv[1:]
    if any(n in ("-h", "--help") for n in names):
        print(__doc__.strip())
        return 0
    label = " / ".join(names) if names else "AI agent"
    names = set(names or AGENTS)

    if comm(1) == "bwrap":
        print("warning: this script runs inside a sandbox and only sees that "
              "sandbox's processes; run it on the host", file=sys.stderr)

    me = os.getpid()
    my_pid_ns, my_net_ns = ns(me, "pid"), ns(me, "net")
    rows = []
    for entry in os.listdir("/proc"):
        if not entry.isdigit() or int(entry) == me:
            continue
        pid = int(entry)
        raw = read(f"/proc/{pid}/cmdline")
        if not raw:
            continue  # kernel thread, or gone already
        argv = [a.decode(errors="replace") for a in raw.rstrip(b"\0").split(b"\0")]
        agent = program(argv)
        if agent not in names:
            continue
        pid_ns = ns(pid, "pid")
        if pid_ns is None:
            if not os.path.exists(f"/proc/{pid}"):
                continue  # exited while we looked
            status, net, where = "UNKNOWN", "?", "cannot inspect (another user's process?)"
        elif pid_ns == my_pid_ns:
            status, net, where = "NOT SANDBOXED", "host", "runs directly on the host"
        else:
            status = "sandboxed"
            net = "host" if ns(pid, "net") == my_net_ns else "own"
            where = sandbox_root(pid) or "own PID namespace"
        rows.append((pid, status, agent, kind(agent, argv), net, where, " ".join(argv)))

    paint = painter()
    if not rows:
        print(paint("32", "✔") + f" no running {label} processes")
        return 0

    width = max(len(r[2]) + (len(r[3]) + 1 if r[3] else 0) for r in rows)
    for pid, status, agent, what, net, where, cmd in sorted(rows):
        symbol, colour = MARKS[status]
        name = f"{agent} {what}" if what else agent
        # pad before colouring, so the escape codes do not shift the columns
        print(paint(colour, f"{symbol} {pid:>7}  {status:<13}")
              + f"  {name:<{width}}  net: {net:<4}  {where}")
        print(paint("2", f"          {cmd}"))

    total = len(rows)
    outside = sum(r[1] == "NOT SANDBOXED" for r in rows)
    unknown = sum(r[1] == "UNKNOWN" for r in rows)

    def count(n, of=None):
        noun = "process" if (of or n) == 1 else "processes"
        verb = "runs" if n == 1 else "run"
        return f"{n} of {of} {label} {noun} {verb}" if of else f"{n} {label} {noun} {verb}"

    print()
    if outside:
        print(paint("1;31", f"✘ {count(outside, total)} OUTSIDE any sandbox."))
        return 1
    if unknown:
        print(paint("33", f"? {unknown} of {total} {label} process(es) could not be inspected."))
        return 2
    print(paint("32", f"✔ {'All ' if total > 1 else ''}{count(total)} in a sandbox."))
    return 0


if __name__ == "__main__":
    sys.exit(main())
