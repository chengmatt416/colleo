"""The RISKY connection to a Claude plan (providers/claude_plan.py)."""

import asyncio
import json
import sys

import pytest

from colleo.config import Config, ConfigError
from colleo.providers import Message, claude_plan, get_provider
from colleo.providers.base import ProviderError

FAKE = """#!{py}
import json, os, sys
n = 0
for line in sys.stdin:
    n += 1
    m = json.loads(line)
    text = m["message"]["content"][-1]["text"]
    if text == "limit":
        print(json.dumps({{"type": "result", "subtype": "success", "is_error": True, "result": "usage limit reached"}}), flush=True)
        continue
    if text == "die":
        sys.exit(1)
    said = f"{{n}} {{text}} {{'ANTHROPIC_API_KEY' in os.environ}} {{'--tools' in sys.argv}}"
    for part in (said[:3], said[3:]):
        print(json.dumps({{"type": "stream_event", "event": {{"delta": {{"type": "text_delta", "text": part}}}}}}), flush=True)
    print(json.dumps({{"type": "result", "subtype": "success", "result": said}}), flush=True)
"""


@pytest.fixture
def exe(tmp_path, monkeypatch):
    p = tmp_path / "claude"
    p.write_text(FAKE.format(py=sys.executable))
    p.chmod(0o755)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "secret")
    return str(p)


async def ask(p, text, system="s"):
    return "".join([d async for d in p.stream([Message("system", system), Message("user", text)])])


def test_off_until_the_risky_switch(monkeypatch):
    monkeypatch.delenv("COLLEO_RISKY_CLAUDE", raising=False)
    with pytest.raises(ConfigError, match="RISKY"):
        get_provider("claude-plan:haiku", Config())


@pytest.mark.skipif(sys.platform == "win32", reason="the fake program is a script")
def test_one_conversation_stays_open_without_keys_or_tools(exe):
    async def go():
        p = claude_plan.ClaudePlanProvider(exe=exe)
        assert await ask(p, "a") == "1 a False True"
        assert await ask(p, "b") == "2 b False True"
        assert await ask(p, "c", system="other") == "1 c False True"  # another chore's prompt: a new one
        await claude_plan.close_open()
        assert await ask(p, "d", system="other") == "1 d False True"
        await claude_plan.close_open()

    asyncio.run(go())


@pytest.mark.skipif(sys.platform == "win32", reason="the fake program is a script")
def test_a_used_up_plan_and_a_dead_program_are_errors(exe):
    async def go():
        p = claude_plan.ClaudePlanProvider(exe=exe)
        for text, why in (("limit", "usage limit"), ("die", "signed in")):
            with pytest.raises(ProviderError, match=why):
                await ask(p, text)
            assert not claude_plan._open
        gen = p.stream([Message("user", "stopped")])
        await anext(gen)
        await gen.aclose()  # Stop in the middle: nothing is left running
        assert not claude_plan._open

    asyncio.run(go())


def test_pictures_go_in_the_users_message():
    from colleo.types import Frame

    frame = Frame(seq=1, t=0.0, jpeg=b"x", width=1, height=1) if "jpeg" in Frame.__annotations__ else None
    _, blocks = claude_plan.content([Message("user", "hi")], [frame] if frame else [])
    assert blocks[-1] == {"type": "text", "text": "hi"}
    assert json.dumps(blocks)
