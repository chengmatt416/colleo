"""The lock around a colleague: it writes only in its own copy of a project.

The coding agents each have their own idea of what needs a question (AGY ran a
command that wrote outside its folder without asking), so none of them is
relied on. The agent and everything it starts run under one macOS sandbox
profile. What it needs outside goes through Colleo, which asks the user and
runs it itself. Without this lock no colleague starts.
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path

SANDBOX = "/usr/bin/sandbox-exec"

# Where the agents keep their sign-in, sessions and caches.
_STATE = (".claude", ".codex", ".gemini", ".npm", ".cache", "Library/Caches")
# What in there steers later runs outside the lock: never writable, or a
# colleague could leave the user's own agent a hook to run.
_STEERING_FILES = (
    ".claude/settings.json",
    ".claude/settings.local.json",
    ".claude/CLAUDE.md",
    ".codex/config.toml",
    ".codex/AGENTS.md",
    ".codex/hooks.json",
    ".gemini/settings.json",
    ".gemini/GEMINI.md",
    ".gemini/antigravity-cli/settings.json",
)
_STEERING_DIRS = (
    ".claude/hooks",
    ".claude/skills",
    ".claude/agents",
    ".claude/commands",
    ".claude/plugins",
    ".codex/rules",
    ".codex/skills",
    ".codex/plugins",
)
_SECRET = (".ssh", ".aws", ".gnupg", ".netrc", ".config/gh", ".colleo")


class LockUnavailable(RuntimeError):
    """This computer cannot lock a colleague in, so none may start."""


def _q(path: str | Path) -> str:
    text = str(path)
    if not text.isprintable():
        raise LockUnavailable("a folder name holds control characters")
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def profile(copy: Path, tmp: Path, socket: Path | None = None, home: Path | None = None) -> str:
    """The sandbox profile. `socket`: the one Colleo channel it may use."""
    home = Path(os.path.realpath(home or Path.home()))
    copy, tmp = Path(os.path.realpath(copy)), Path(os.path.realpath(tmp))
    rx = re.escape(str(home)).replace('"', '\\"')
    subs = lambda paths: " ".join(f"(subpath {_q(p)})" for p in paths)  # noqa: E731
    lines = [
        "(version 1)",
        "(allow default)",
        "(deny file-write*)",
        f"(allow file-write* {subs([copy, tmp, *(home / s for s in _STATE)])}",
        f'  (regex #"^{rx}/\\.claude\\.json") (regex #"^/private/tmp/claude-[0-9a-f]+-cwd$")',
        '  (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/ptmx")',
        '  (regex #"^/dev/(ttys[0-9]+|fd/.*|dtracehelper)$"))',
        f"(deny file-write* {subs(home / d for d in (*_STEERING_FILES, *_STEERING_DIRS))})",
        f"(deny file-read* {subs(home / s for s in _SECRET)})",
        # The app's own control channel would let it click and type unasked.
        f"(deny network-outbound (remote unix-socket (subpath {_q(home / '.colleo')})))",
        # No steering of other apps: AppleScript, or opening something with them.
        "(deny appleevent-send)",
        "(deny lsopen)",
        '(deny process-exec (literal "/usr/bin/osascript") (literal "/usr/bin/open"))',
    ]
    if socket is not None:
        sock = Path(os.path.realpath(socket.parent)) / socket.name
        lines.append(f"(allow network-outbound (remote unix-socket (literal {_q(sock)})))")
        lines.append(f"(allow file-read* (literal {_q(sock)}))")
    return "\n".join(lines)


def locked(argv: list[str], copy: Path, tmp: Path, socket: Path | None = None, home: Path | None = None) -> list[str]:
    """`argv` inside the lock."""
    if sys.platform != "darwin" or not os.access(SANDBOX, os.X_OK):
        raise LockUnavailable("colleagues need macOS: this computer has no sandbox to keep them in their own copy")
    return [SANDBOX, "-p", profile(copy, tmp, socket, home), *argv]


def child_env(tmp: Path, extra: dict[str, str] | None = None, env: dict[str, str] | None = None) -> dict[str, str]:
    """The user's environment without keys, tokens and ways to push."""
    env = dict(os.environ if env is None else env)
    drop = re.compile(r"KEY|TOKEN|SECRET|PASSWORD|CREDENTIAL|^SSH_|^COLLEO|^CLAUDE|^ANTHROPIC|^OPENAI|^GIT_", re.I)
    out = {k: v for k, v in env.items() if not drop.search(k)}
    # Every push goes to an address that does not exist; merging is Colleo's.
    pairs = [
        ("url.colleo-no-push:.pushInsteadOf", scheme)
        for scheme in ("https://", "http://", "ssh://", "git@", "git://", "/", "file://")
    ]
    pairs += [("credential.helper", ""), ("commit.gpgsign", "false")]
    out["GIT_CONFIG_COUNT"] = str(len(pairs))
    for i, (key, value) in enumerate(pairs):
        out[f"GIT_CONFIG_KEY_{i}"], out[f"GIT_CONFIG_VALUE_{i}"] = key, value
    out.update(GIT_TERMINAL_PROMPT="0", TMPDIR=str(tmp), CLAUDE_CODE_TMPDIR=str(tmp))
    out.update(extra or {})
    return out
