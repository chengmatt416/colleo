"""The Ubuntu app (clients/linux/app) without a display: what it may start and
send, how questions are answered, what is kept, where drawings go. A recorder
stands in for the client, the brain and the windows."""

import importlib
import json
import os
import re
import subprocess
import sys
import textwrap
import time
from pathlib import Path
from types import SimpleNamespace

import pytest

from colleo.config import DEFAULT_KEY_ENVS

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "clients/linux/app"
NAMES = ("models", "store", "core", "words", "ink", "computer", "desktop", "preview")


def load():
    # Short names: scripts/ has a words.py too, so they do not stay in sys.modules.
    kept = {n: sys.modules.pop(n, None) for n in NAMES}
    sys.path.insert(0, str(APP))
    try:
        return SimpleNamespace(**{n: importlib.import_module(n) for n in NAMES})
    finally:
        sys.path.remove(str(APP))
        for name, module in kept.items():
            sys.modules.pop(name, None)
            if module:
                sys.modules[name] = module


app = load()


class Port(app.core.Port):
    def __init__(self, keys=("OPENAI_API_KEY",), front=("gedit", 7)):
        self.saved, self.front, self.time = keys, front, 100.0
        self.ops, self.timers, self.brains, self.stops, self.spoken, self.mic = [], [], [], 0, [], []
        self.has_keyboard = True

    def send(self, op):
        self.ops.append(op)

    def start_brain(self, spec, options, done):
        self.brains.append((spec, options))
        done("ws://127.0.0.1:1/v1/session", "")

    def stop_brain(self):
        self.stops += 1

    def later(self, seconds, fn):
        timer = SimpleNamespace(seconds=seconds, fn=fn, on=True)
        timer.cancel = lambda: setattr(timer, "on", False)
        self.timers.append(timer)
        return timer

    def front_app(self):
        return self.front

    def keys(self):
        return self.saved

    def typing(self):
        return self.has_keyboard

    def speak(self, text):
        self.spoken.append(text)

    def microphone(self, on, why):
        self.mic.append((on, why))

    def now(self):
        return self.time

    def sent(self, kind):
        return [o["data"] for o in self.ops if o.get("op") == "send" and o["kind"] == kind]

    def hello(self):
        return [o for o in self.ops if o.get("op") == "hello"][-1]


def make(tmp_path, port=None, **settings):
    port = port or Port()
    s = app.store.Settings(tmp_path / "app.json")
    for k, v in settings.items():
        s.set(k, v)
    memory = app.store.Memory(tmp_path / "memory")
    return app.core.App(port, s, app.store.History(tmp_path / "history.json"), memory, app.words.Words()), port


def connected(tmp_path, **settings):
    a, port = make(tmp_path, **settings)
    a.connect()
    a.handle({"event": "ready", "session": "s1", "stt": "whisper:turbo", "takeover": True})
    return a, port


def brain(a, kind, **data):
    a.handle({"event": "brain", "type": kind, "data": data})


# ---- what a session may do


def test_a_script_never_acts_and_drive_needs_the_users_yes(tmp_path):
    a, port = make(tmp_path, provider="Demo", mode="drive", driveConsent=True)
    a.connect()
    assert port.hello()["mode"] == "dry-run"
    b, _ = make(tmp_path / "b", provider="OpenAI", mode="drive")
    assert b.mode == "background"
    b.settings.set("driveConsent", True)
    assert b.mode == "drive"
    b.practising = True
    assert b.mode == "dry-run", "the wizard's try-out touches nothing"


def test_background_names_one_app_or_does_not_start(tmp_path):
    a, port = make(tmp_path, provider="OpenAI")
    a.act_ask("write it down")
    assert port.hello()["private"] == "pid:7" and a.view()["bound"] == "gedit" and port.hello()["takeover"] is False
    b, nothing = make(tmp_path / "b", Port(front=None), provider="OpenAI")
    b.act_ask("write it down")
    assert not nothing.brains and not nothing.ops and b.problem and not b.wanted


def test_no_key_no_brain(tmp_path):
    a, port = make(tmp_path, Port(keys=()), provider="Anthropic")
    a.act_ask("hello")
    assert not port.brains and "needs a key" in a.answer


def test_consent_names_who_and_a_no_forgets_the_request(tmp_path):
    a, port = make(tmp_path, provider="OpenAI")
    a.act_ask("hello")
    a.handle({"event": "consent", "recipients": ["OpenAI (api.openai.com)"], "question": "Send?"})
    assert a.view()["consent"]["recipients"] == "OpenAI (api.openai.com)"
    assert not [o for o in port.ops if o.get("op") in ("consent", "text")], "nothing goes before the answer"
    a.do({"a": "consent", "ok": False})
    assert port.ops[-1] == {"op": "consent", "ok": False}
    a.handle({"event": "closed", "error": "you did not accept"})
    assert a.status == "off" and not a.wanted and not a.problem


def test_the_app_never_accepts_for_the_user():
    for f in APP.rglob("*.py"):
        assert "--yes" not in f.read_text(encoding="utf-8"), f.name


def test_a_request_waits_for_its_session(tmp_path):
    a, port = make(tmp_path, provider="OpenAI")
    a.act_ask("hello")
    assert not [o for o in port.ops if o["op"] == "text"]
    a.handle({"event": "ready", "session": "s1"})
    assert {"op": "text", "text": "hello", "replay": False} in port.ops


def test_the_open_shortcut_closes_only_a_bar_that_has_the_keyboard(tmp_path):
    a, port = connected(tmp_path)
    a.do({"a": "open"})
    port.has_keyboard, before = False, a.focus
    a.do({"a": "open"})
    assert a.expanded and a.focus == before + 1, "it takes the keyboard"
    port.has_keyboard = True
    a.do({"a": "open"})
    assert not a.expanded


def test_starting_without_an_app_open_is_no_problem(tmp_path):
    a, port = make(tmp_path, Port(front=None), provider="OpenAI")
    a.do({"a": "connect", "quiet": True})
    assert not a.problem and not port.brains


# ---- questions


def ask(a, kind="confirm", **more):
    data = {"summary": "press return (send)", "prompt": "Which?", "options": ["A", "B"], "countdown_s": 60, **more}
    brain(a, f"{kind}.request", **{f"{kind}_id": "q1"}, **data)


def test_an_approval_typed_before_the_question_could_be_read_does_not_count(tmp_path):
    a, port = connected(tmp_path)
    ask(a)
    a.do({"a": "reply", "id": "q1", "value": True})
    assert not port.sent("confirm.reply")
    port.time += 1
    a.do({"a": "reply", "id": "other", "value": True})
    assert not port.sent("confirm.reply")
    a.do({"a": "reply", "id": "q1", "value": True})
    assert port.sent("confirm.reply") == [{"confirm_id": "q1", "approved": True}]


def test_a_no_counts_at_once_and_so_does_running_out_of_time(tmp_path):
    a, port = connected(tmp_path)
    ask(a)
    a.do({"a": "reply", "id": "q1", "value": False})
    ask(a)
    waits = [t for t in port.timers if t.on]
    assert waits[-1].seconds == 60
    waits[-1].fn()
    assert [r["approved"] for r in port.sent("confirm.reply")] == [False, False]


@pytest.mark.parametrize("value", [0, 3, True, "1", 1.0])
def test_only_an_option_on_the_list_answers(tmp_path, value):
    a, port = connected(tmp_path)
    ask(a, "decision")
    port.time += 1
    a.do({"a": "reply", "id": "q1", "value": value})
    assert not port.sent("decision.reply") and a.prompt


def test_an_option_goes_with_its_words(tmp_path):
    a, port = connected(tmp_path)
    ask(a, "decision")
    port.time += 1
    a.do({"a": "reply", "id": "q1", "value": 2})
    assert port.sent("decision.reply") == [{"decision_id": "q1", "choice": 2, "label": "B"}]


def test_stop_ends_the_question_the_call_and_the_waiting_requests(tmp_path):
    a, port = connected(tmp_path, voiceSource="computer")
    a.do({"a": "call"})
    assert a.live and port.mic == [(True, "live")]
    ask(a)
    a.do({"a": "stop"})
    assert {"op": "stop"} in port.ops and port.sent("live.stop") and port.mic[-1] == (False, "live")
    assert port.sent("confirm.reply") == [{"confirm_id": "q1", "approved": False}]
    assert not a.live and a.prompt is None and a.answer == "Stopped"


def test_the_real_mouse_is_lent_only_with_the_drive_switch(tmp_path):
    a, port = connected(tmp_path)
    a.do({"a": "takeover"})
    assert not port.sent("takeover.set") and a.problem
    a.settings.set("driveConsent", True)
    a.do({"a": "takeover"})
    assert port.sent("takeover.set") == [{"on": True}]


# ---- plans


def plan(a, state="review", rev=1):
    step = {"id": "s1", "title": "Open it", "status": "pending", "origin": "plan", "details": []}
    brain(
        a,
        "plan.updated",
        plan_id="p1",
        task_id="1",
        rev=rev,
        state=state,
        title="T",
        summary="",
        assumptions=[],
        steps=[step],
    )


def test_a_plan_waits_unless_the_user_let_plans_start(tmp_path):
    a, port = connected(tmp_path)
    plan(a)
    assert a.plan_deadline is None and not port.sent("plan.reply")
    a.do({"a": "plan_start"})
    assert port.sent("plan.reply") == [{"plan_id": "p1", "action": "start", "rev": 1}]


def test_touching_a_plan_that_starts_by_itself_holds_it(tmp_path):
    a, port = connected(tmp_path, planAutoAccept=True)
    plan(a)
    timer = port.timers[-1]
    assert timer.on and timer.seconds == 10
    a.do({"a": "plan_hold"})
    assert not timer.on
    plan(a, rev=2)
    assert a.plan_deadline is None, "it stays held"


# ---- a paired phone


def test_a_phone_cannot_change_what_only_the_user_here_may(tmp_path):
    a, _ = connected(tmp_path)
    before = dict(a.settings.values)
    for key, value in [
        ("driveConsent", True),
        ("confirmRisky", True),
        ("captureMode", "app"),
        ("mode", "drive"),
        ("speed", "9"),
    ]:
        brain(a, "settings.set", key=key, value=value)
    assert a.settings.values == before
    brain(a, "settings.set", key="speed", value="1")
    assert a.settings["speed"] == 1.0


# ---- the words


@pytest.mark.parametrize(
    "line, said",
    [
        ("click 712 116", ("Clicked", "")),
        ("press ctrl+s", ("Pressed {0}", "ctrl+s")),
        ("press #3", ("Pressed", "")),
        (r'type "say \"hi\""', ('Typed "{0}"', 'say "hi"')),
        ('point 3 4 "Search"', ('Pointed at "{0}"', "Search")),
        ("point 3 4", ("Pointed", "")),
        ("done", ("Done", "")),
    ],
)
def test_steps_are_told_in_plain_words(line, said):
    assert app.core.step_words(line) == said


def test_the_words_say_computer_and_every_own_sentence_is_whole():
    lang = ROOT / "src/colleo/lang"
    w = app.words.Words("zh-Hant", (lang, APP / "ui/lang"))
    assert not [v for v in w.table().values() if "Mac" in v and "macOS" not in v]
    own = json.loads((APP / "ui/lang/zh-Hant.json").read_text(encoding="utf-8"))
    for english, chinese in own.items():
        assert sorted(re.findall(r"\{\d\}", english)) == sorted(re.findall(r"\{\d\}", chinese)), english
    assert app.words.Words("en")("On this Mac") == "On this computer"


def test_the_language_is_the_users_then_the_systems():
    have = {"zh-Hant", "zh-Hans", "fr", "pt-BR"}
    assert app.words.pick("", ["zh_TW.UTF-8"], have) == "zh-Hant"
    assert app.words.pick("", ["zh_CN"], have) == "zh-Hans"
    assert app.words.pick("fr", ["zh_TW"], have) == "fr"
    assert app.words.pick("", ["xx_YY", "pt_PT"], have) == "pt-BR"
    assert app.words.pick("", [], have) == "en"


def test_the_team_page_script_still_has_what_is_replaced():
    script = (ROOT / "src/colleo/phone/worker/app.js.txt").read_text(encoding="utf-8")
    assert "function trMac(text) {" in app.words.for_team_page(script, "zh-Hant")


def test_the_models_and_the_key_names_are_the_brains():
    for _, vendor, key, *_ in app.models.PROVIDERS:
        if key:
            assert key == DEFAULT_KEY_ENVS[vendor][0]


# ---- what is kept


def test_settings_take_only_what_they_can_be(tmp_path):
    path = tmp_path / "app.json"
    path.write_text(
        json.dumps({"mode": "anything", "countdown": 9999, "driveConsent": "yes", "speed": True, "extra": 1})
    )
    s = app.store.Settings(path)
    assert (s["mode"], s["countdown"], s["driveConsent"], s["speed"]) == ("background", 120, False, 0.5)
    assert not s.set("nothing", 1) and s.set("speed", 1)
    assert path.stat().st_mode & 0o777 == 0o600
    path.write_text("{")
    assert app.store.Settings(path).values == app.store.DEFAULTS


def test_memory_keeps_no_secret_and_can_be_cleared(tmp_path):
    m = app.store.Memory(tmp_path / "m")
    m.record("My password is hunter2")
    m.record("Remember that I prefer short answers")
    m.record("send it with sk1234567890abcdefghijkl please")
    text = m.path.read_text()
    assert "hunter2" not in text and "sk1234567890" not in text
    assert "short answers" in m.context()
    m.clear()
    assert not m.path.exists() and m.context() == ""


def test_a_memory_folder_others_can_change_is_not_written(tmp_path):
    (tmp_path / "m").mkdir()
    (tmp_path / "m").chmod(0o777)
    m = app.store.Memory(tmp_path / "m")
    m.record("hello")
    assert not m.path.exists()


def test_a_task_the_app_did_not_see_end_is_stopped(tmp_path):
    path = tmp_path / "h.json"
    path.write_text(json.dumps([{"run": "s#1", "state": "active"}, "junk", {}]))
    assert [t["state"] for t in app.store.History(path).tasks] == ["stopped"]


# ---- drawings


def test_a_drawing_lands_where_its_frame_was():
    board = app.ink.Board()
    event = {"region": [100, 50, 800, 400], "frame": [400, 200], "element": None}
    assert board.line({**event, "line": "box 10 20 30 40"}, [0, 0, 1600, 900], 0) is None
    assert board.items[0]["rect"] == [120, 90, 60, 80]
    x, y, label = board.line({**event, "line": 'point 10 20 "Here"'}, [0, 0, 1600, 900], 0)
    assert (x, y, label) == (120, 90, "Here")
    assert board.line({**event, "line": "not a line"}, [0, 0, 1600, 900], 0) is None
    assert board.expire(0) and not board.expire(1000) and not board.items


# ---- the programs behind it


def test_the_brain_gets_the_saved_keys_and_none_of_the_shells():
    env = app.computer.child_env(
        {"PATH": "/bin", "OPENAI_API_KEY": "shell", "COLLEO_OWNER_BRAIN": "x"},
        {"GEMINI_API_KEY": "own", "XAI_API_KEY": ""},
        "tok",
    )
    assert "OPENAI_API_KEY" not in env and "COLLEO_OWNER_BRAIN" not in env and "XAI_API_KEY" not in env
    assert (env["GEMINI_API_KEY"], env["COLLEO_APP_KEYS"], env["COLLEO_OWNER_TOKEN"]) == (
        "own",
        "GEMINI_API_KEY",
        "tok",
    )
    assert env["COLLEO_EXIT_WITH_APP"] == "1"


def gone(pid):
    try:
        return Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()[0] == "Z"
    except OSError:
        return True


@pytest.mark.skipif(sys.platform != "linux", reason="reads /proc")
def test_an_app_that_dies_takes_the_brain_and_the_client_with_it(tmp_path):
    # A crash runs no cleanup code: the closed pipes have to do it.
    stand_in = tmp_path / "AppRun"
    stand_in.write_text(
        textwrap.dedent(f"""\
        #!{sys.executable}
        import os, socket, sys
        if sys.argv[1] == "brain":
            s = socket.create_server(("127.0.0.1", int(sys.argv[3])))
        open(r"{tmp_path}/" + sys.argv[1], "w").write(str(os.getpid()))
        sys.stdin.read()
        """)
    )
    stand_in.chmod(0o755)
    host = tmp_path / "host.py"
    host.write_text(
        textwrap.dedent(f"""\
        import sys, time
        sys.path.insert(0, {str(APP)!r})
        import computer
        b = computer.Brain()
        assert b.ensure("fake:demo", [], {{}}, {{}}) == ""
        c = computer.Client(b, [("talk", "ctrl+space")], print, print)
        time.sleep(60)
        """)
    )
    env = {**os.environ, "COLLEO_APPRUN": str(stand_in), "XDG_STATE_HOME": str(tmp_path)}
    process = subprocess.Popen([sys.executable, str(host)], env=env)
    try:
        files = [tmp_path / "brain", tmp_path / "client"]
        end = time.monotonic() + 15
        while time.monotonic() < end and not all(f.exists() and f.read_text() for f in files):
            time.sleep(0.05)
        pids = [int(f.read_text()) for f in files]
        assert not any(map(gone, pids))
        process.kill()
        process.wait(10)
        while time.monotonic() < end and not all(map(gone, pids)):
            time.sleep(0.05)
        assert all(map(gone, pids))
    finally:
        process.kill()
        process.wait(10)


def test_a_brain_that_does_not_start_says_why_without_a_key(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path))
    stand_in = tmp_path / "AppRun"
    stand_in.write_text('#!/bin/sh\necho "error: bad key $OPENAI_API_KEY" >&2\nexit 1\n')
    stand_in.chmod(0o755)
    b = app.computer.Brain(lambda: str(stand_in))
    why = b.ensure("openai:x", [], {}, {"OPENAI_API_KEY": "sk-very-private"})
    assert "error: bad key" in why and "sk-very-private" not in why


# ---- the desktop


def test_the_stop_key_for_gnome():
    d = app.desktop
    assert d.accelerator("ctrl+alt+space") == "<Control><Alt>space"
    assert d.gnome({"XDG_CURRENT_DESKTOP": "ubuntu:GNOME"}) and not d.gnome({"XDG_CURRENT_DESKTOP": "KDE"})
    assert d.wayland({"XDG_SESSION_TYPE": "wayland"}) and not d.wayland({"XDG_SESSION_TYPE": "x11"})


def test_start_at_login_is_one_file(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path))
    d = app.desktop.Desktop.__new__(app.desktop.Desktop)
    d.command = "/usr/bin/colleo-app"
    d.login(True)
    assert "Exec=/usr/bin/colleo-app --background\n" in d.autostart.read_text()
    d.login(False)
    d.login(False)
    assert not d.autostart.exists()


def test_the_pages_load_nothing_from_outside():
    for f in (APP / "ui").glob("*.js"):
        text = f.read_text(encoding="utf-8")
        assert not re.search(r"""(import|fetch|src\s*=)\s*\(?\s*["'`]https?:""", text), f.name
        for markup in re.findall(r"innerHTML = (.*)", text):
            assert "${" not in markup, "only fixed markup: text goes in as text"


# ---- the live preview


def test_the_preview_shows_a_window_the_user_does_not_see():
    want = app.preview.wanted
    assert want(True, "background", True, False, False, 7, 9)
    assert not want(True, "background", True, False, False, 7, 7), "it is in front already"
    assert want(True, "background", True, True, False, 7, 7), "Hand back stays in reach"
    for off in ((False, "background", True), (True, "drive", True), (True, "background", False)):
        assert not want(*off, False, False, 7, 9)
    assert not want(True, "background", True, False, True, 7, 9), "hidden for this task"
    area = SimpleNamespace(width=1600, height=1000)
    assert app.preview.size(False, 0.5, area) == (300, 220)
    assert app.preview.size(True, 0.5, area) == (992, 540)
    assert app.preview.size(True, 2, area) == (480, 720)


def test_take_over_pauses_and_hand_back_goes_on(tmp_path):
    a, port = connected(tmp_path, provider="OpenAI")
    a.ready["target_pid"] = 7
    raised = []
    port.bring_forward = raised.append
    a.do({"a": "preview_take"})
    assert a.hands_on and raised == [7] and port.sent("task.pause")
    brain(a, "run.state", paused=True, takeover=False)
    assert a.hands_on
    a.do({"a": "preview_take"})
    assert not a.hands_on and port.sent("task.resume") and raised == [7]
    a.do({"a": "preview_hide"})
    assert a.preview_dismissed
    brain(a, "task.updated", task_id="2", title="next", state="active")
    assert not a.preview_dismissed, "the next task shows it again"
