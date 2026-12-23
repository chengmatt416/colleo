"""The Ubuntu package's window (clients/linux/packaging/deb): what it starts,
how the client's consent question reaches its buttons, and that no run outlives
it. A shell script stands in for the launcher; no display, brain or keyring."""

import importlib.util
import os
import re
import select
import signal
import subprocess
import sys
import textwrap
import time
from pathlib import Path

import pytest

from colleo.config import DEFAULT_KEY_ENVS

pytestmark = pytest.mark.skipif(sys.platform != "linux", reason="the Ubuntu package runs on Linux")

LINUX = Path(__file__).resolve().parents[1] / "clients/linux"
WINDOW = LINUX / "packaging/deb/colleo_window.py"
DESKTOP = LINUX / "packaging/deb/ai.colleo.app.desktop"


@pytest.fixture(scope="module")
def window():
    spec = importlib.util.spec_from_file_location("colleo_window", WINDOW)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def gone(pid):
    """True once `pid` ended (a zombie nobody reaped here counts)."""
    try:
        return Path(f"/proc/{pid}/stat").read_text().rpartition(")")[2].split()[0] == "Z"
    except OSError:
        return True


def wait_for(check, seconds=10):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        if check():
            return True
        time.sleep(0.02)
    return False


def finish(run, answer=None):
    """Read a run to its end, answering its question: (lines, questions, code)."""
    lines, questions = [], []
    while True:
        assert select.select([run.fd], [], [], 10)[0], f"no output; so far {lines}"
        came = run.read()
        if came is None:
            return lines, questions, run.close()
        lines += came[0]
        if came[1]:
            questions.append(came[1])
            run.answer(answer)


def test_the_menu_entry_has_the_app_id_the_portal_checks(window):
    # GNOME binds the Wayland stop shortcut only for an app id whose .desktop is installed.
    rust = (LINUX / "src/monitor.rs").read_text()
    assert f'DEFAULT_APP_ID: &str = "{window.APP_ID}"' in rust
    assert DESKTOP.stem == window.APP_ID
    entry = DESKTOP.read_text()
    assert f"Icon={window.APP_ID}\n" in entry and f"StartupWMClass={window.APP_ID}\n" in entry
    build = (LINUX / "packaging/build-deb.sh").read_text()
    assert f"usr/share/applications/{window.APP_ID}.desktop" in build
    assert "Exec=/usr/lib/colleo/window/colleo_window.py\n" in entry


def test_the_window_waits_for_the_question_the_client_asks(window):
    rust = (LINUX.parent / "core/src/consent.rs").read_text()
    question = re.search(r'let question = format!\(\s*"(.*?)"\s*\);', rust, re.S).group(1)
    assert re.sub(r"\\\n\s*", "", question).endswith(window.QUESTION_END)


def test_the_window_never_accepts_for_the_user(window):
    for mode in [m for _, m in window.MODES]:
        assert "--yes" not in window.command("hi", mode, "gedit")
    assert '"--yes"' not in WINDOW.read_text()


def test_the_command_line(window):
    argv = window.command("--yes", "background", "gedit", launcher="/x/AppRun")
    # The request is one argument after --text, whatever it looks like.
    assert argv[:5] == ["/x/AppRun", "--text", "--yes", "--mode", "background"]
    assert argv[-2:] == ["--private", "gedit"]
    assert "--private" not in window.command("hi", "dry-run")
    assert window.MODES[0][1] == "dry-run", "dry run stays the default"


def test_keys_go_to_the_brains_own_variables_and_only_there(window):
    for _, spec, key_name in window.MODELS:
        if key_name:
            assert key_name == DEFAULT_KEY_ENVS[spec.partition(":")[0]][0]
    base = {"PATH": "/bin"}
    env = window.environment(base, "openai:gpt-6-luna", "OPENAI_API_KEY", "test-key")
    assert env == {"PATH": "/bin", "COLLEO_PROVIDER": "openai:gpt-6-luna", "OPENAI_API_KEY": "test-key"}
    assert window.environment(base) == base, "the config file decides"


def test_what_cannot_start_says_why(window):
    assert window.problem("hi", "dry-run", "", "", "") == ""
    assert window.problem("hi", "background", "gedit", "OPENAI_API_KEY", "k") == ""
    assert "Type what" in window.problem("", "dry-run", "", "", "")
    assert "one app" in window.problem("hi", "background", "", "", "")
    assert "needs a key" in window.problem("hi", "dry-run", "", "OPENAI_API_KEY", "")


def test_the_model_choice_is_kept_and_a_broken_file_means_the_demo(window, tmp_path):
    path = tmp_path / "colleo/window.json"
    assert window.load_choice(path) == "fake:demo"
    window.save_choice(path, "openai:other")
    assert window.load_choice(path) == "openai:other"
    assert window.MODELS[window.preset_of("openai:other")][0] == "OpenAI"
    assert window.MODELS[window.preset_of("")][1] == ""
    for broken in ("{", "[]", '{"model": 3}', "{}"):
        path.write_text(broken)
        assert window.load_choice(path) == "fake:demo"


def test_output_comes_in_whole_lines_whatever_the_chunks(window):
    text = "say: 你好\r\nsecond\nColleo sends ... Press Enter to accept, " + window.QUESTION_END
    out, lines, questions = window.Output(), [], []
    for byte in text.encode():
        got, question = out.feed(bytes([byte]))
        lines += got
        questions += [question] if question else []
    assert lines == ["say: 你好", "second"]
    assert len(questions) == 1 and questions[0].startswith("Colleo sends")


ASKS = """\
    [ -t 0 ] || exit 9
    echo "session"
    printf 'Colleo sends your screen. Press Enter to accept, %s' "$QUESTION_END" >&2
    read -r answer
    [ -z "$answer" ] || { echo "you did not accept"; exit 1; }
    echo "accepted"
"""


@pytest.mark.parametrize(
    "yes, last, code", [(True, "accepted", 0), (False, "you did not accept", 1)], ids=["accept", "decline"]
)
def test_the_buttons_answer_the_client(window, tmp_path, yes, last, code):
    script = tmp_path / "run.sh"
    script.write_text(textwrap.dedent(ASKS))
    run = window.Run(["/bin/sh", str(script)], {**os.environ, "QUESTION_END": window.QUESTION_END})
    lines, questions, status = finish(run, yes)
    assert (lines, status) == (["session", last], code), "the answer itself is not echoed"
    assert len(questions) == 1


def test_stop_ends_the_run(window):
    run = window.Run(["/bin/sh", "-c", 'trap "echo stopped; exit 143" TERM; echo up; while :; do sleep 0.05; done'], {})
    assert select.select([run.fd], [], [], 10)[0]
    run.stop()
    lines, _, status = finish(run)
    assert "stopped" in lines and status == 143
    run.kill()  # nothing left: no error


def test_a_window_that_dies_takes_its_run_with_it(tmp_path):
    # A crash runs no cleanup code: the kernel's hang-up has to do it.
    host = tmp_path / "host.py"
    host.write_text(
        textwrap.dedent(f"""\
        import importlib.util, time
        spec = importlib.util.spec_from_file_location("w", {str(WINDOW)!r})
        w = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(w)
        run = w.Run(["/bin/sh", "-c", 'sleep 60 & echo "$$ $!" > "{tmp_path}/pids"; wait'], {{}})
        time.sleep(60)
        """)
    )
    process = subprocess.Popen([sys.executable, str(host)])
    pids = tmp_path / "pids"
    try:
        assert wait_for(lambda: pids.exists() and pids.read_text().endswith("\n"))
        launcher, child = map(int, pids.read_text().split())
        assert not gone(launcher) and not gone(child)
        process.send_signal(signal.SIGKILL)
        process.wait(10)
        assert wait_for(lambda: gone(launcher) and gone(child))
    finally:
        process.kill()
        process.wait(10)
