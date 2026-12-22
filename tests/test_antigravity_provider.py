"""Tests for `antigravity:` (`agy acp`) provider and Quota-Smart Auto Router.

Never runs the real `agy` CLI or makes network calls: uses fake executables in a
throwaway folder and an in-memory JSON-RPC ACP transport.
"""

from __future__ import annotations

import asyncio
import json
import stat
import sys
from pathlib import Path
from types import SimpleNamespace

import pytest

from colleo import accounts, first_model
from colleo.cli import _key_vendor, antigravity_plan_check
from colleo.config import Config
from colleo.providers import antigravity, chatgpt, get_provider
from colleo.providers.base import Message, ProviderError
from colleo.types import Frame

posix_only = pytest.mark.skipif(sys.platform == "win32", reason="POSIX file ownership checks")
FRAME = Frame(b"\xff\xd8jpeg", 80, 50, 0.0)


def make_exe(path: Path, body: str = "#!/bin/sh\nexit 0\n", mode: int = 0o755) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(body, encoding="utf-8")
    path.chmod(mode)
    return path


class FakeACPTransport(chatgpt.Transport):
    """In-memory `agy acp` server speaking ACP JSON-RPC 2.0."""

    def __init__(
        self,
        *,
        models: list[str] | None = None,
        chunks: list[str] | None = None,
        fail_models: dict[str, str] | None = None,
        emit_tool_call: bool = False,
        ask_permission: bool = False,
    ):
        self.models = models or [
            "gemini-4-neon-high",
            "gemini-4-neon-medium",
            "gemini-4-neon-low",
            "gemini-4-carbon-high",
            "gemini-4-carbon-low",
            "gemini-helium-medium",
            "gemini-helium-low",
            "gemini-4-hydrogen-medium",
            "gemini-4-hydrogen-low",
        ]
        self.chunks = chunks if chunks is not None else ["click 250 200\n", 'done "clicked"']
        self.fail_models = fail_models or {}
        self.emit_tool_call = emit_tool_call
        self.ask_permission = ask_permission
        self.inbox: asyncio.Queue[dict | None] = asyncio.Queue()
        self.sent: list[dict] = []
        self.active_models: dict[str, str] = {}
        self._sid_counter = 0

    async def send(self, msg: dict) -> None:
        self.sent.append(msg)
        method = msg.get("method")
        rid = msg.get("id")
        params = msg.get("params") or {}
        if method == "initialize":
            self.inbox.put_nowait(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "result": {"protocolVersion": 1, "agentCapabilities": {"promptCapabilities": {"image": True}}},
                }
            )
        elif method == "session/new":
            self._sid_counter += 1
            sid = f"sess-{self._sid_counter}"
            self.inbox.put_nowait(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "result": {
                        "sessionId": sid,
                        "models": {"availableModels": [{"modelId": m, "name": m} for m in self.models]},
                    },
                }
            )
        elif method == "session/set_model":
            sid = params["sessionId"]
            mid = params["modelId"]
            self.active_models[sid] = mid
            self.inbox.put_nowait({"jsonrpc": "2.0", "id": rid, "result": {}})
        elif method == "session/prompt":
            sid = params["sessionId"]
            mid = self.active_models.get(sid, "")
            if mid in self.fail_models:
                self.inbox.put_nowait(
                    {"jsonrpc": "2.0", "id": rid, "error": {"code": -32000, "message": self.fail_models[mid]}}
                )
                return
            if self.ask_permission:
                self.inbox.put_nowait(
                    {
                        "jsonrpc": "2.0",
                        "id": "srv-1",
                        "method": "session/request_permission",
                        "params": {"sessionId": sid, "tool": "run_command"},
                    }
                )
                return
            if self.emit_tool_call:
                self.inbox.put_nowait(
                    {
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {"sessionId": sid, "update": {"sessionUpdate": "tool_call", "title": "bash"}},
                    }
                )
                return
            for ch in self.chunks:
                self.inbox.put_nowait(
                    {
                        "jsonrpc": "2.0",
                        "method": "session/update",
                        "params": {
                            "sessionId": sid,
                            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": ch}},
                        },
                    }
                )
            self.inbox.put_nowait(
                {
                    "jsonrpc": "2.0",
                    "id": rid,
                    "result": {
                        "stopReason": "end_turn",
                        "usage": {"inputTokens": 690, "outputTokens": 24, "thoughtTokens": 12},
                    },
                }
            )
        elif method == "session/close":
            self.inbox.put_nowait({"jsonrpc": "2.0", "id": rid, "result": {}})

    async def recv(self) -> dict | None:
        return await self.inbox.get()

    async def close(self) -> None:
        self.inbox.put_nowait(None)


def collect(provider: antigravity.AntigravityProvider, messages: list[Message], images=(FRAME,)) -> str:
    async def run() -> str:
        try:
            return "".join([c async for c in provider.stream(messages, images=images)])
        finally:
            await antigravity.close_all()

    return asyncio.run(run())


# ------------------------------------------------------------------ CLI discovery & security
@posix_only
def test_find_agy_checks_trusted_locations_and_strips_keys(tmp_path, monkeypatch):
    monkeypatch.setattr(chatgpt, "_candidate_dirs", lambda h: [str(h / ".local/bin")])
    home = tmp_path / "home"
    exe = make_exe(home / ".gemini/antigravity-cli/bin/agy")
    assert antigravity.find_agy(None, env={"PATH": "/usr/bin"}, home=home) == str(exe)

    # Explicit relative path or world-writable directory is rejected
    assert antigravity.find_agy(SimpleNamespace(agy_bin="./agy"), env={}, home=home) is None
    bad_dir = tmp_path / "world"
    bad_exe = make_exe(bad_dir / "agy")
    bad_dir.chmod(bad_dir.stat().st_mode | stat.S_IWOTH)
    try:
        assert antigravity.find_agy(SimpleNamespace(agy_bin=str(bad_exe)), env={}, home=home) is None
    finally:
        bad_dir.chmod(0o755)

    # child_env never forwards GEMINI_API_KEY or ambient ANTIGRAVITY_CSRF_TOKEN
    env = antigravity.child_env(
        str(exe),
        env={
            "HOME": str(home),
            "GEMINI_API_KEY": "AIza-secret",
            "OPENAI_API_KEY": "sk-secret",
            "ANTIGRAVITY_CSRF_TOKEN": "csrf-secret",
            "ANTIGRAVITY_LS_ADDRESS": "localhost:9999",
        },
        home=home,
    )
    assert "GEMINI_API_KEY" not in env
    assert "OPENAI_API_KEY" not in env
    assert "ANTIGRAVITY_CSRF_TOKEN" not in env
    assert "ANTIGRAVITY_LS_ADDRESS" not in env


def test_workdir_writes_zero_tool_custom_agent(tmp_path):
    wd = antigravity.ensure_workdir(str(tmp_path / "agy-wd"))
    agent_md = Path(wd) / ".agents" / "agents" / "colleo_planner.md"
    text = agent_md.read_text(encoding="utf-8")
    assert "excludeDefaultComponents: true" in text
    assert "commandExecutionPolicy: off" in text
    assert "tools: []" in text
    assert _key_vendor("antigravity:auto") is None
    assert _key_vendor("agy:gemini-4-carbon-low") is None


# ------------------------------------------------------------------ Quota parsing & Auto Router
SAMPLE_USAGE_JSON = json.dumps(
    {
        "status": "SUCCESS",
        "command": {
            "name": "usage",
            "data": {
                "groups": [
                    {
                        "name": "Gemini Models",
                        "buckets": [
                            {
                                "id": "gemini-weekly",
                                "window": "weekly",
                                "remaining_fraction": 0.94,
                                "reset_time": "2026-12-28T04:05:39Z",
                            },
                            {
                                "id": "gemini-5h",
                                "window": "5h",
                                "remaining_fraction": 0.82,
                                "reset_time": "2026-12-21T12:18:24Z",
                            },
                        ],
                    },
                    {
                        "name": "Claude and GPT models",
                        "buckets": [
                            {"id": "3p-weekly", "window": "weekly", "remaining_fraction": 0.0},
                            {"id": "3p-5h", "window": "5h", "disabled": True, "remaining_fraction": 1.0},
                        ],
                    },
                ]
            },
        },
    }
)


def test_parse_usage_json_extracts_fractions_only():
    snap = antigravity.parse_usage_json("spinner\r" + SAMPLE_USAGE_JSON)
    assert snap is not None
    assert snap.gemini_weekly == pytest.approx(0.94)
    assert snap.gemini_5h == pytest.approx(0.82)
    assert snap.gemini_min == pytest.approx(0.82)
    assert not snap.gemini_exhausted
    assert "5h 82%" in snap.summary_line()


def test_auto_router_tiers_escalates_and_conserves_quota():
    abundant = antigravity.QuotaSnapshot(gemini_weekly=0.95, gemini_5h=0.85)
    conserving = antigravity.QuotaSnapshot(gemini_weekly=0.60, gemini_5h=0.20)
    critical = antigravity.QuotaSnapshot(gemini_weekly=0.40, gemini_5h=0.08)

    # 1. Simple direct UI action -> fast tier (Hydrogen Low)
    fast_msgs = [
        Message("system", "You are Colleo."),
        Message("user", "Task: open Safari\nConfirmed commands: none\nTurn 1 of 6. Reply with command lines only."),
    ]
    d_fast = antigravity.route_turn("auto", fast_msgs, [FRAME], quota=abundant)
    assert d_fast.tier == "fast"
    assert d_fast.primary == "gemini-4-hydrogen-low"

    # 2. Visual pixel grounding on moderate UI task -> standard tier (Carbon Low when abundant)
    std_msgs = [
        Message("system", "You are Colleo."),
        Message(
            "user",
            "Task: fill the departure city with Taipei and select next Friday on the calendar\n"
            "Confirmed commands: none\nTurn 1 of 6. Reply with command lines only.",
        ),
    ]
    d_std = antigravity.route_turn("auto", std_msgs, [FRAME], quota=abundant)
    assert d_std.tier == "standard"
    assert d_std.primary == "gemini-4-carbon-low"

    # When 5h quota drops to conserving (20%) or critical (8%), standard shifts to Helium/Hydrogen Low!
    assert antigravity.route_turn("auto", std_msgs, [FRAME], quota=conserving).primary == "gemini-helium-low"
    assert antigravity.route_turn("auto", std_msgs, [FRAME], quota=critical).primary == "gemini-4-hydrogen-low"

    # 3. Analytical / Guide mode -> deep tier (Neon Medium)
    guide_msgs = [
        Message("system", "You are Colleo in Guide mode"),
        Message("user", "User asks: explain how to configure DNS settings here\nMode: guide.\nTurn 1 of 6."),
    ]
    d_guide = antigravity.route_turn("auto", guide_msgs, [FRAME], quota=abundant)
    assert d_guide.tier == "deep"
    assert d_guide.primary == "gemini-4-neon-medium"

    # 4. Mid-task refusal / stale_target -> self-healing escalation to Neon High!
    stuck_msgs = [
        Message("system", "You are Colleo."),
        Message(
            "user",
            "Task: open Safari\nConfirmed commands: press cmd+space (refused: background mode)\n"
            "Feedback: press cmd+space refused\nTurn 2 of 6. Reply with command lines only.",
        ),
    ]
    d_esc = antigravity.route_turn("auto", stuck_msgs, [FRAME], quota=abundant)
    assert d_esc.tier == "deep"
    assert d_esc.primary == "gemini-4-neon-high"

    # 5. Free/Plus tier account without Neon or Carbon automatically filters to Helium/Hydrogen
    free_avail = {"gemini-helium-high", "gemini-helium-medium", "gemini-helium-low", "gemini-4-hydrogen-low"}
    d_free = antigravity.route_turn("auto", stuck_msgs, [FRAME], available_models=free_avail, quota=abundant)
    assert d_free.primary == "gemini-helium-high"

    # 6. Explicit pinned model stays pinned
    d_pin = antigravity.route_turn("gemini-4-carbon-high", fast_msgs, [FRAME], quota=critical)
    assert d_pin.tier == "pinned"
    assert d_pin.primary == "gemini-4-carbon-high"


# ------------------------------------------------------------------ ACP streaming & fail-closed safety
def test_stream_delivers_lines_strips_fences_and_records_usage(tmp_path):
    fake = FakeACPTransport(chunks=["```text\nclick 250 ", '200\ndone "ok"\n```'])
    p = antigravity.AntigravityProvider(
        "auto",
        workdir=str(tmp_path / "wd"),
        argv=["/fake/agy", "acp"],
        transport_factory=lambda argv, cwd: fake,
        quota_cache=None,
    )
    msgs = [Message("system", "SYS"), Message("user", "Task: open Safari\nTurn 1 of 6.")]
    out = collect(p, msgs)
    assert out == 'click 250 200\ndone "ok"\n'
    assert p.last_routed_model == "gemini-4-hydrogen-low"
    assert p.timing.input_tokens == 690
    assert p.timing.output_tokens == 24
    assert p.coordinate_space == "norm1000"


def test_stream_falls_back_when_primary_model_hits_rate_limit(tmp_path):
    fake = FakeACPTransport(
        chunks=['click 500 500\ndone "fallback worked"\n'],
        fail_models={"gemini-4-carbon-low": "429 RESOURCE_EXHAUSTED: model capacity limit"},
    )
    p = antigravity.AntigravityProvider(
        "auto",
        workdir=str(tmp_path / "wd"),
        argv=["/fake/agy", "acp"],
        transport_factory=lambda argv, cwd: fake,
        quota_cache=None,
    )
    msgs = [
        Message("system", "SYS"),
        Message("user", "Task: fill the departure and arrival fields on the booking form\nTurn 1 of 6."),
    ]
    out = collect(p, msgs)
    assert 'done "fallback worked"' in out
    assert p.last_routed_model == "gemini-helium-medium"


def test_stream_fails_closed_on_tool_call_or_permission_request(tmp_path):
    for kw in ({"emit_tool_call": True}, {"ask_permission": True}):
        fake = FakeACPTransport(**kw)
        p = antigravity.AntigravityProvider(
            "auto",
            workdir=str(tmp_path / "wd"),
            argv=["/fake/agy", "acp"],
            transport_factory=lambda argv, cwd: fake,  # noqa: B023
            quota_cache=None,
        )
        with pytest.raises(ProviderError, match="does not allow"):
            collect(p, [Message("user", "Task: click 10 10")])


def test_exhausted_gemini_quota_reports_reset_time(tmp_path):
    cache = antigravity.QuotaCache()
    cache.set(
        "/fake/agy",
        antigravity.QuotaSnapshot(
            gemini_weekly=0.50,
            gemini_5h=0.0,
            gemini_5h_reset="2026-12-21T12:18:24Z",
            fetched_at=9e12,
        ),
    )
    fake = FakeACPTransport()
    p = antigravity.AntigravityProvider(
        "auto",
        agy_bin="/fake/agy",
        workdir=str(tmp_path / "wd"),
        argv=["/fake/agy", "acp"],
        transport_factory=lambda argv, cwd: fake,
        quota_cache=cache,
    )
    with pytest.raises(ProviderError, match="0%.*2026-12-21T12:18:24Z"):
        collect(p, [Message("user", "Task: click 10 10")])


def test_first_model_and_doctor_support_antigravity(tmp_path):
    picked = first_model.pick(
        lambda _: False,
        lambda: False,
        lambda: [],
        antigravity_signed_in=lambda: True,
    )
    assert picked == "antigravity:auto"
    cfg = Config(provider="antigravity:auto")
    p = get_provider("antigravity:", cfg)
    assert p.name == "antigravity:auto"
    line, fix = antigravity_plan_check(cfg, find=lambda _: "/opt/bin/agy", status=lambda _: "signed-in")
    assert "signed in with Antigravity; selected" in line
    assert fix is None
    lines = accounts.summary({"codex": accounts.MISSING, "claude": accounts.MISSING, "antigravity": accounts.SIGNED_IN})
    assert (
        lines[2]
        == "Antigravity (agy): signed in; use colleagues only (the main model needs an API key or a ChatGPT plan)"
    )
