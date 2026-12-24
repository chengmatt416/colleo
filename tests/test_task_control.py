"""Pause and resume, mouse takeover for one task, and words while it works.
Real WebSocket frames, scripted models, no OS input."""

import asyncio
import json

import pytest

from colleo.decide.fake import FakeDecider
from colleo.providers.fake import FakeProvider
from colleo.server import commander
from colleo.server.session import HEADER
from test_server import ack, client, frame, send

CAPS = ["task.pause", "task.steer", "takeover", "drag.path", "react"]


class Turns(FakeProvider):
    """One scripted reply per turn; keeps what each turn was asked."""

    def __init__(self, *turns):
        super().__init__()
        self.turns = list(turns)
        self.prompts = []

    async def stream(self, messages, **kw):
        self.prompts.append("\n".join(m.content for m in messages))
        reply = self.turns.pop(0) if self.turns else 'done "ok"\n'
        if callable(reply):
            reply = await reply()
        for line in reply.splitlines(True):
            yield line


class Client:
    """The app's side: acknowledges commands, sends a new frame after each,
    and keeps every event."""

    def __init__(self, ws, auto=True):
        self.ws, self.auto, self.seq, self.events = ws, auto, 17, []
        self.new = asyncio.Condition()

    async def run(self):
        async for msg in self.ws:
            if isinstance(msg, bytes):
                continue
            e = json.loads(msg)
            async with self.new:
                self.events.append((e["type"], e["data"]))
                self.new.notify_all()
            if e["type"] == "computer.commands" and self.auto:
                for c in e["data"]["cmds"]:
                    await ack(self.ws, c)
                await self.push()

    async def push(self):
        self.seq += 1
        color = "white" if self.seq % 2 else "gray"
        await self.ws.send(frame(self.seq, color))
        await send(self.ws, "media.frame.meta", seq=self.seq, display=7)

    async def wait(self, kind, count=1, /, **fields):
        def hits():
            return [d for k, d in self.events if k == kind and fields.items() <= d.items()]

        async with asyncio.timeout(30):
            async with self.new:
                await self.new.wait_for(lambda: len(hits()) >= count)
        return hits()[count - 1]

    def lines(self):
        return [
            (c["line"], c["mode"])
            for k, d in self.events
            if k == "computer.commands"
            for c in d["cmds"]
            if not c["line"].startswith("done")
        ]


class session:
    """client() plus a Client reading in the background."""

    def __init__(self, monkeypatch, provider, decider=None, caps=CAPS, mode="background", **kw):
        monkeypatch.setattr("colleo.server.session.get_provider", lambda *_: provider)
        monkeypatch.setattr("colleo.server.control.get_provider", lambda *_: provider)
        # The scripted model stands for a real one here.
        for where in ("session", "dispatch"):
            monkeypatch.setattr(f"colleo.server.{where}.scripted", lambda *_: False)
        d = decider or FakeDecider({"risk": 0.0})
        for where in ("session", "control", "voice"):
            monkeypatch.setattr(f"colleo.server.{where}.get_decider", lambda *_: d)
        self.cm = client(mode, capabilities=caps, **kw)

    async def __aenter__(self):
        ws, s = await self.cm.__aenter__()
        self.c = Client(ws)
        self.reader = asyncio.create_task(self.c.run())
        return self.c, s

    async def __aexit__(self, *exc):
        self.reader.cancel()
        await asyncio.gather(self.reader, return_exceptions=True)
        return await self.cm.__aexit__(*exc)


def test_touching_the_mouse_pauses_and_resume_continues_the_same_task(monkeypatch):
    gate = asyncio.Event()

    async def second():
        await gate.wait()
        return "click 9 9\n"

    p = Turns("click 4 6\n", second, 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("computer.commands")
            async with asyncio.timeout(30):
                while len(p.prompts) < 2:  # the second turn is being written
                    await asyncio.sleep(0.02)
            await send(c.ws, "computer.input.nack", scope="user-input", cmd_ids=[], released=[])
            assert (await c.wait("run.state", paused=True))["reason"] == "input"
            await c.wait("computer.label.updated", label="Paused")
            gate.set()  # the model answers while the user holds the mouse
            await asyncio.sleep(0.3)
            assert [line for line, _ in c.lines()] == ["click 4 6"]  # nothing ran
            assert s.current is not None and not s.job.done()
            await send(c.ws, "task.resume")
            await c.wait("run.state", paused=False)
            await c.push()
            await c.wait("task.updated", state="done")
            assert "handed control back" in p.prompts[-1]
            assert len(s.tasks.list()) == 1

    asyncio.run(run())


@pytest.mark.parametrize("begun", [False, True], ids=["on its way", "begun"])
def test_a_click_caught_by_the_users_hand_does_not_end_the_task(monkeypatch, begun):
    """The client drops it and never answers: the task pauses at once and goes on later."""
    p = Turns("click 4 6\n", 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            c.auto = False
            await send(c.ws, "input.text.append", text="press the button")
            cmd = (await c.wait("computer.commands"))["cmds"][0]["cmd_id"]
            await send(c.ws, "computer.input.nack", scope="user-input", cmd_ids=[cmd] if begun else [], released=[])
            await c.wait("run.state", paused=True)
            c.auto = True
            await send(c.ws, "task.resume")
            await c.wait("run.state", paused=False)
            async with asyncio.timeout(8):  # not the 30 s of an answer that never comes
                while not [d for k, d in c.events if k == "task.updated" and d["state"] in ("done", "stopped")]:
                    await c.push()
                    await asyncio.sleep(0.1)
            assert [d["state"] for k, d in c.events if k == "task.updated"][-1] == "done"
            assert "handed control back" in p.prompts[-1]

    asyncio.run(run())


def test_a_client_without_pause_still_stops(monkeypatch):
    async def forever():
        await asyncio.sleep(30)

    async def run():
        async with session(monkeypatch, Turns(forever), caps=[]) as (c, s):
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("computer.label.updated", label="Thinking")
            await asyncio.sleep(0.1)
            await send(c.ws, "computer.input.nack", scope="user-input", cmd_ids=[], released=[])
            await c.wait("task.updated", state="stopped")
            assert s.job.done()

    asyncio.run(run())


def test_esc_twice_stops_a_paused_task_and_the_queue(monkeypatch):
    async def forever():
        await asyncio.sleep(30)

    async def run():
        async with session(monkeypatch, Turns(forever)) as (c, s):
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("computer.label.updated", label="Thinking")
            await asyncio.sleep(0.1)
            await send(c.ws, "input.text.append", text="after that open the calendar")
            await c.wait("voice.routed", route="queue")
            await send(c.ws, "task.pause")
            await c.wait("run.state", paused=True)
            await send(c.ws, "computer.input.nack", scope="escape", cmd_ids=[], released=[])
            await c.wait("run.state", paused=False)
            await c.wait("task.updated", 2, state="stopped")
            await asyncio.sleep(0.1)
            assert not s.queued and s.current is None and s.job.done()

    asyncio.run(run())


def test_the_agent_asks_for_the_mouse_and_gives_it_back_with_the_task(monkeypatch):
    p = Turns('takeover "The canvas ignores background drags"\n', "drag 4 4 40 40 60 20\n", 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="sketch a hill")
            ask = await c.wait("takeover.request")
            assert "canvas" in ask["reason"]
            await send(c.ws, "takeover.reply", takeover_id=ask["takeover_id"], approved=True)
            await c.wait("run.state", takeover=True)
            await c.wait("computer.commands")
            await c.wait("task.updated", state="done")
            await c.wait("run.state", takeover=False)
            assert [m for _, m in c.lines()] == ["drive"]
            assert s.mode == "background" and not s.consent
            assert 'takeover "why"' in p.prompts[0] and 'takeover "why"' not in p.prompts[1]
            with pytest.raises(ValueError):
                s.validate_mode("drive")  # one task only

    asyncio.run(run())


@pytest.mark.parametrize("approved", [False, None])
def test_a_refused_takeover_keeps_working_in_the_background(monkeypatch, approved):
    monkeypatch.setattr("colleo.server.control.TAKEOVER_WAIT_S", 0.2)
    p = Turns('takeover "It would be easier"\n', "click 4 6\n", 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="press the button")
            ask = await c.wait("takeover.request")
            if approved is not None:
                await send(c.ws, "takeover.reply", takeover_id=ask["takeover_id"], approved=approved)
            await c.wait("task.updated", state="done")
            assert [m for _, m in c.lines()] == ["background"]
            assert "did not allow mouse takeover" in p.prompts[1]

    asyncio.run(run())


def test_the_user_takes_the_mouse_mid_task_and_a_state_report_does_not_end_it(monkeypatch):
    go = asyncio.Event()

    async def later():
        await go.wait()
        return "click 9 9\n"

    p = Turns(later, "click 4 6\n", 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="press the button")
            await c.wait("computer.label.updated", label="Thinking")
            await asyncio.sleep(0.1)
            await send(c.ws, "takeover.set", on=True)
            await c.wait("run.state", takeover=True)
            await send(c.ws, "client.state", held=[], pointer=dict(x=1, y=1), drive_consent=False)
            go.set()
            await c.wait("task.updated", state="done")
            assert all(m == "drive" for _, m in c.lines()) and c.lines()

    asyncio.run(run())


def test_takeover_is_refused_without_the_apps_token_or_the_capability(monkeypatch):
    async def run():
        async with session(monkeypatch, Turns(), owner_token=None) as (c, s):
            await send(c.ws, "takeover.set", on=True)
            await c.wait("error")
            assert s.mode == "background" and s.takeover_from is None
        async with session(monkeypatch, Turns(), caps=["task.pause"]) as (c, s):
            await send(c.ws, "takeover.set", on=True)
            await c.wait("error")
            assert s.mode == "background"

    asyncio.run(run())


def test_words_steer_queue_and_ask_while_the_task_goes_on(monkeypatch):
    go = asyncio.Event()

    async def first():
        await go.wait()
        return 'click 4 6\ndone "first idea"\n'

    p = Turns(first)

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="write a title")
            await c.wait("computer.label.updated", label="Thinking")
            await asyncio.sleep(0.1)
            first_job = s.job
            await send(c.ws, "input.text.append", text="use a big font")
            await c.wait("voice.routed")
            await s.take_words("actually make it blue", spoken=True)
            assert (await c.wait("voice.routed", 2, route="steer"))["text"] == "actually make it blue"
            await s.take_words("after that open the calendar", spoken=True)
            assert not first_job.done()  # speech never cancelled the work
            p.turns = ['done "blue title"\n', 'done "calendar open"\n']
            go.set()
            await c.wait("task.updated", 2, state="done")
            asked = [x for x in p.prompts if "make it blue" in x]
            assert asked, "the correction reached the running task"
            assert [t.title for t in s.tasks.list()][:2] == ["write a title", "after that open the calendar"]

    asyncio.run(run())


def test_a_question_is_answered_without_touching_the_task(monkeypatch):
    go = asyncio.Event()

    async def first():
        await go.wait()
        return 'done "ok"\n'

    p = Turns(first, "I am writing the title.")

    async def run():
        async with session(monkeypatch, p, FakeDecider({"risk": 0.0, "route": "question"})) as (c, s):
            await send(c.ws, "input.text.append", text="write a title")
            await c.wait("computer.label.updated", label="Thinking")
            await asyncio.sleep(0.1)
            await send(c.ws, "input.text.append", text="how far along are you")
            assert (await c.wait("say"))["text"] == "I am writing the title."
            assert not s.job.done()
            go.set()
            await c.wait("task.updated", state="done")

    asyncio.run(run())


@pytest.mark.parametrize(
    "text,kind",
    [
        ("stop", "stop"),
        ("Colleo, stop.", "stop"),
        ("no, the other one", "steer"),
        ("actually use the blue one", "steer"),
        ("after that email Dana", "queue"),
        ("when you're done open Mail", "queue"),
        ("之後打開日曆", "queue"),
        ("不是這個", "steer"),
        ("notes are open now", None),
        ("nobody knows", None),
        ("", "ignore"),
    ],
)
def test_clear_words_are_sorted_offline(text, kind):
    r = commander.by_words(text)
    assert (r.kind if r else None) == kind


def test_without_a_verdict_background_talk_is_ignored_and_typed_text_is_not():
    talk = "we had pasta on Tuesday with everyone"
    assert commander.fallback(talk, spoken=True).kind == "ignore"
    assert commander.fallback(talk, spoken=False).kind == "steer"
    assert commander.fallback("Colleo what is this", spoken=True).kind == "question"
    assert commander.fallback("click the red one", spoken=True).kind == "steer"


def test_its_own_voice_is_not_a_request():
    said = [(10.0, "I opened the notes app and made the title blue.")]
    assert commander.is_echo("opened the notes app and made the title", said, 12.0)
    assert not commander.is_echo("open the calendar and add lunch", said, 12.0)
    assert not commander.is_echo("opened the notes app and made the title", said, 60.0)


@pytest.mark.parametrize(
    "text,choice",
    [("the second one", 2), ("option one", 1), ("two", 2), ("work please", 1), ("一", 1), ("neither of them", None)],
)
def test_a_spoken_choice(text, choice):
    assert commander.spoken_choice(text, ["Work", "Personal"]) == choice


def pcm(level, ms, seq):
    n = 24 * ms
    sample = level.to_bytes(2, "little", signed=True) + (-level).to_bytes(2, "little", signed=True)
    return HEADER.pack(2, 0.5, seq) + sample * (n // 2)


async def speak(ws, start, ms=900):
    seq = start
    for level, length in ((3000, ms), (0, 900)):
        for _ in range(length // 30):
            seq += 1
            await ws.send(pcm(level, 30, seq))
    return seq


@pytest.mark.parametrize("spec", ["voice:mac", "voice:provider", "antigravity-live:auto"])
def test_continuous_voice_starts_a_task_and_talking_on_does_not_stop_it(monkeypatch, spec):
    heard = ["write a poem in the notes app", "make the title blue"]

    class STT:
        async def transcribe(self, pcm, rate):
            return heard.pop(0)

    monkeypatch.setattr("colleo.server.voice.pick_stt", lambda *_: STT())
    go = asyncio.Event()

    async def first():
        await go.wait()
        return "click 4 6\n"

    p = Turns(first, 'done "ok"\n')
    d = FakeDecider({"risk": 0.0, "addressed_to_agent": 0.9, "intent_complete": 0.9, "route": "steer"})

    async def run():
        async with session(monkeypatch, p, d) as (c, s):
            await send(c.ws, "live.start", provider=spec)
            await c.wait("live.state", on=True)
            seq = await speak(c.ws, 0)
            await c.wait("task.updated", title="write a poem in the notes app")
            await c.wait("computer.label.updated", label="Thinking")
            job = s.job
            await speak(c.ws, seq)
            await c.wait("voice.routed", route="steer")
            assert not job.done() and s.job is job
            go.set()
            await c.wait("task.updated", state="done")
            assert "make the title blue" in p.prompts[-1]
            await send(c.ws, "live.stop")
            await c.wait("live.state", on=False)

    asyncio.run(run())


def test_apples_speech_gets_the_frame_range_and_background_talk_starts_nothing(monkeypatch):
    monkeypatch.setattr("colleo.server.voice.local_speech.downloaded", lambda *a, **k: None)
    d = FakeDecider({"risk": 0.0, "addressed_to_agent": 0.1, "intent_complete": 0.9})

    async def run():
        async with session(monkeypatch, Turns(), d, caps=[*CAPS, "speech.local"]) as (c, s):
            s.cfg.stt = "openai:gpt-4o-mini-transcribe"
            await send(c.ws, "live.start", provider="voice:mac")
            await c.wait("live.state", on=True, provider="voice:mac")
            await speak(c.ws, 100)
            ask = await c.wait("speech.request")
            assert 100 < ask["from_seq"] < ask["to_seq"] <= 160
            await send(c.ws, "speech.result", utterance_id=ask["utterance_id"], text="see you on Tuesday then")
            await asyncio.sleep(0.3)
            assert not s.tasks.list()

    asyncio.run(run())


def test_an_unfinished_sentence_waits_for_its_rest(monkeypatch):
    heard = ["open the notes app and", "make the title blue"]

    class STT:
        async def transcribe(self, pcm, rate):
            return heard.pop(0)

    monkeypatch.setattr("colleo.server.voice.pick_stt", lambda *_: STT())
    d = FakeDecider({"risk": 0.0, "addressed_to_agent": 0.9, "intent_complete": 0.9})

    async def run():
        async with session(monkeypatch, Turns(), d) as (c, s):
            await send(c.ws, "live.start", provider="voice:mac")
            await c.wait("live.state", on=True)
            seq = await speak(c.ws, 0)
            await speak(c.ws, seq)
            await c.wait("task.updated", title="open the notes app and make the title blue")

    asyncio.run(run())


def test_provider_voice_is_refused_while_voice_stays_here(monkeypatch):
    async def run():
        async with session(monkeypatch, Turns()) as (c, s):
            s.cfg.stt = "whisper-local"
            await send(c.ws, "live.start", provider="voice:provider")
            assert "stays on this Mac" in (await c.wait("live.state", on=False))["error"]

    asyncio.run(run())


def test_react_asks_once_per_task_then_runs(monkeypatch):
    line = "react 5s when object 10 10 40 20 press up; stop when still 900 0 0 100 90"
    p = Turns(line + "\n", line + "\n", 'done "ok"\n')

    async def run():
        async with session(monkeypatch, p) as (c, s):
            await send(c.ws, "input.text.append", text="play the runner game")
            ask = await c.wait("confirm.request")
            assert ask["summary"] == "play by itself for 5 s (press up)"
            await send(c.ws, "confirm.reply", confirm_id=ask["confirm_id"], approved=True)
            await c.wait("task.updated", state="done")
            assert len(c.lines()) == 2
            assert sum(k == "confirm.request" for k, _ in c.events) == 1

    asyncio.run(run())
