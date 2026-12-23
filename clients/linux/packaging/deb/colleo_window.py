#!/usr/bin/python3 -I
"""The Colleo window of the Ubuntu package: type a request, pick a mode, watch it run.

It only starts the same launcher the `colleo` command runs (AppRun) and shows
what the client prints. Every rule stays in the client and the brain: the
modes, the safety gate, and the consent before the first frame. The client
asks for that consent in a terminal, so it gets a pseudo-terminal here and its
question becomes two buttons; this window never passes --yes.

A model key is kept in the login keyring (libsecret) and handed only to the
run it starts, as its environment: never to a file, a log or the command line.

Runs on the distribution's Python (python3-gi, GTK 4), not the bundled one.
GTK is loaded in main(), so the rest is tested without a display.
"""

import codecs
import fcntl
import json
import os
import pty
import signal
import subprocess
import sys
import termios
from pathlib import Path

APP_ID = "ai.colleo.app"  # monitor.rs DEFAULT_APP_ID: the portal wants this .desktop installed
LAUNCHER = Path(__file__).resolve().parents[1] / "AppRun"
# How the client's consent question ends (core/src/consent.rs).
QUESTION_END = "or type n and Enter to stop: "
# The client gives up on a task after 30 s unless told otherwise: too short for a real model.
SECONDS = 600
# After Stop, how long the launcher gets to end its client and brain.
STOP_GRACE_MS = 5000

# (label, vendor:model, the variable its key goes in), as in the Mac app (BrainLaunch.swift).
# An empty spec leaves the choice to the config file.
MODELS = [
    ("Demo: dry run only, no key", "fake:demo", ""),
    ("OpenRouter", "openrouter:anthropic/claude-haiku-5.5", "OPENROUTER_API_KEY"),
    ("OpenAI", "openai:gpt-6-luna", "OPENAI_API_KEY"),
    ("Anthropic", "anthropic:claude-haiku-5-5", "ANTHROPIC_API_KEY"),
    ("Gemini", "gemini:gemini-3.1-flash-lite", "GEMINI_API_KEY"),
    ("DeepSeek", "deepseek:deepseek-flash", "DEEPSEEK_API_KEY"),
    ("Ollama on this computer", "ollama:qwen3-vl:4b-instruct", ""),
    ("ChatGPT plan (codex login)", "chatgpt:default", ""),
    ("From my config file", "", ""),
]
MODES = [
    ("Dry run: plan only, touch nothing", "dry-run"),
    ("Guide: explain, never act", "guide"),
    ("Background: act in one app", "background"),
]


def command(text, mode, app="", launcher=LAUNCHER):
    """The launcher's command line for one request."""
    argv = [str(launcher), "--text", text, "--mode", mode, "--seconds", str(SECONDS)]
    return [*argv, "--private", app] if app else argv


def problem(text, mode, app, key_name, key):
    """Why this run cannot start, in plain words; empty when it can."""
    if not text:
        return "Type what Colleo should do first."
    if mode == "background" and not app:
        return "Background acts in one app: write its name, for example gedit."
    if key_name and not key:
        return "This model needs a key. Open Model and paste it, or pick Demo."
    return ""


def environment(base, spec="", key_name="", key=""):
    """The run's environment: the user's own, plus the model and key picked here."""
    env = dict(base)
    if spec:
        env["COLLEO_PROVIDER"] = spec
    if key_name and key:
        env[key_name] = key
    return env


class Output:
    """Splits what the client writes into whole lines and its consent question."""

    def __init__(self):
        self._decode = codecs.getincrementaldecoder("utf-8")(errors="replace").decode
        self._rest = ""

    def feed(self, data):
        """(finished lines, the question now waiting for an answer or None)."""
        *lines, self._rest = (self._rest + self._decode(data)).split("\n")
        question = None
        if self._rest.endswith(QUESTION_END):
            question, self._rest = self._rest, ""
        return [line.rstrip("\r") for line in lines], question


class Run:
    """One request: the launcher in its own session, on a pseudo-terminal.

    The terminal is the session's controlling one, so when this window dies,
    even from a crash, the kernel hangs up the launcher, the client and the
    brain: no run goes on with nobody watching.
    """

    def __init__(self, argv, env):
        self.fd, child = pty.openpty()
        try:
            attrs = termios.tcgetattr(child)
            attrs[3] &= ~termios.ECHO  # the answer is not printed back
            termios.tcsetattr(child, termios.TCSANOW, attrs)
            self.process = subprocess.Popen(
                argv,
                stdin=child,
                stdout=child,
                stderr=child,
                env=env,
                start_new_session=True,
                preexec_fn=lambda: fcntl.ioctl(0, termios.TIOCSCTTY, 0),
            )
        except BaseException:
            os.close(self.fd)
            raise
        finally:
            os.close(child)
        self._output = Output()

    def read(self):
        """What came since the last call, as Output.feed; None once the run closed its terminal."""
        try:
            data = os.read(self.fd, 65536)
        except OSError:  # EIO: every process holding the terminal is gone
            return None
        return self._output.feed(data) if data else None

    def answer(self, yes):
        os.write(self.fd, b"\n" if yes else b"n\n")

    def stop(self):
        """Ask the launcher to end: it stops the client and the brain it started."""
        if self.process.poll() is None:
            self.process.terminate()

    def kill(self):
        """End whatever is left of the run's own process group."""
        try:
            os.killpg(self.process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass

    def close(self):
        """The exit code; call it after read() returned None."""
        os.close(self.fd)
        return self.process.wait()


def load_choice(path):
    """The saved model spec, or the demo when there is none that can be read."""
    try:
        spec = json.loads(path.read_text(encoding="utf-8"))["model"]
        return spec if isinstance(spec, str) else MODELS[0][1]
    except (OSError, ValueError, KeyError, TypeError):
        return MODELS[0][1]


def save_choice(path, spec):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"model": spec}), encoding="utf-8")


def preset_of(spec):
    """The row of MODELS a saved spec belongs to: the same spec, else the same vendor."""
    vendor = spec.partition(":")[0]
    specs = [m[1] for m in MODELS]
    if spec in specs:
        return specs.index(spec)
    return next((i for i, s in enumerate(specs) if s.partition(":")[0] == vendor), len(MODELS) - 1)


def main():
    import gi

    gi.require_version("Gtk", "4.0")
    gi.require_version("Secret", "1")
    from gi.repository import Gio, GLib, Gtk, Secret

    schema = Secret.Schema.new(APP_ID, Secret.SchemaFlags.NONE, {"account": Secret.SchemaAttributeType.STRING})
    choice_file = Path(GLib.get_user_config_dir()) / "colleo" / "window.json"

    class Window(Gtk.ApplicationWindow):
        def __init__(self, app):
            super().__init__(application=app, title="Colleo", default_width=620, default_height=560)
            self.run = None
            self.closing = False
            self.key = ""

            self.text = Gtk.Entry(placeholder_text="What should Colleo do?", hexpand=True)
            self.text.connect("activate", lambda _: self.start())
            self.go = Gtk.Button(label="Start", css_classes=["suggested-action"])
            self.go.connect("clicked", lambda _: self.start())
            self.halt = Gtk.Button(label="Stop", css_classes=["destructive-action"], sensitive=False)
            self.halt.connect("clicked", lambda _: self.stop())
            ask = Gtk.Box(spacing=8)
            for w in (self.text, self.go, self.halt):
                ask.append(w)

            self.mode = Gtk.DropDown.new_from_strings([label for label, _ in MODES])
            self.app = Gtk.Entry(placeholder_text="Only this app (optional, like gedit)", hexpand=True)
            how = Gtk.Box(spacing=8)
            how.append(self.mode)
            how.append(self.app)

            self.model = Gtk.DropDown.new_from_strings([label for label, _, _ in MODELS])
            self.spec = Gtk.Entry(placeholder_text="vendor:model")
            self.key_entry = Gtk.PasswordEntry(show_peek_icon=True, hexpand=True)
            self.save = Gtk.Button(label="Save key")
            self.save.connect("clicked", lambda _: self.save_key())
            keys = Gtk.Box(spacing=8)
            keys.append(self.key_entry)
            keys.append(self.save)
            setup = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin_top=8)
            for w in (self.model, self.spec, keys):
                setup.append(w)
            self.setup = Gtk.Expander(child=setup)

            self.question = Gtk.Label(wrap=True, xalign=0)
            yes = Gtk.Button(label="Accept and send", css_classes=["suggested-action"])
            yes.connect("clicked", lambda _: self.answer(True))
            no = Gtk.Button(label="Do not send")
            no.connect("clicked", lambda _: self.answer(False))
            buttons = Gtk.Box(spacing=8, halign=Gtk.Align.END)
            buttons.append(no)
            buttons.append(yes)
            asked = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
            asked.append(self.question)
            asked.append(buttons)
            self.consent = Gtk.Revealer(child=asked)

            self.log = Gtk.TextView(
                editable=False, cursor_visible=False, monospace=True, wrap_mode=Gtk.WrapMode.WORD_CHAR
            )
            scroll = Gtk.ScrolledWindow(child=self.log, vexpand=True, has_frame=True)

            page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
            for side in ("top", "bottom", "start", "end"):
                getattr(page, f"set_margin_{side}")(16)
            for w in (ask, how, self.setup, self.consent, scroll):
                page.append(w)
            self.set_child(page)
            self.connect("close-request", lambda _: self.close_window())

            saved = load_choice(choice_file)
            self.model.set_selected(preset_of(saved))
            self.model_changed(saved)
            self.model.connect("notify::selected", lambda *_: self.model_changed())
            self.text.grab_focus()

        # ---- model and key

        def key_name(self):
            """The key variable of the vendor written in the model field."""
            vendor = self.spec.get_text().strip().partition(":")[0]
            return next((k for _, s, k in MODELS if k and s.partition(":")[0] == vendor), "")

        def model_changed(self, spec=None):
            label, preset, key_name = MODELS[self.model.get_selected()]
            self.spec.set_text(preset if spec is None else spec)
            self.spec.set_sensitive(bool(preset) and preset != "fake:demo")
            self.setup.set_label(f"Model: {label}")
            self.key = ""
            self.key_entry.set_text("")
            self.key_entry.set_sensitive(bool(key_name))
            self.save.set_sensitive(bool(key_name))
            if key_name:
                Secret.password_lookup(schema, {"account": key_name}, None, self.key_found, key_name)

        def key_found(self, _source, result, name):
            try:
                key = Secret.password_lookup_finish(result) or ""
            except GLib.Error as e:
                return self.say(f"The keyring did not answer: {e.message}")
            if name == self.key_name() and not self.key:
                self.key = key
                self.key_entry.set_property("placeholder-text", "Key saved in your keyring" if key else name)

        def save_key(self):
            name, key = self.key_name(), self.key_entry.get_text().strip()
            if not name or not key:
                return
            self.key = key  # used for this window's runs even when the keyring refuses it
            self.key_entry.set_text("")
            label = f"Colleo: {name}"
            Secret.password_store(
                schema, {"account": name}, Secret.COLLECTION_DEFAULT, label, key, None, self.key_saved
            )

        def key_saved(self, _source, result):
            try:
                Secret.password_store_finish(result)
            except GLib.Error as e:
                return self.say(f"The key is not saved, only kept until you close this window: {e.message}")
            self.key_entry.set_property("placeholder-text", "Key saved in your keyring")

        # ---- one run

        def say(self, line):
            buffer = self.log.get_buffer()
            buffer.insert(buffer.get_end_iter(), line + "\n")
            self.log.scroll_mark_onscreen(buffer.create_mark(None, buffer.get_end_iter(), False))

        def start(self):
            if self.run:
                return
            text, app, spec = (w.get_text().strip() for w in (self.text, self.app, self.spec))
            mode, name = MODES[self.mode.get_selected()][1], self.key_name()
            key = self.key or os.environ.get(name, "") if name else ""
            self.log.get_buffer().set_text("")
            if why := problem(text, mode, app, name, key):
                self.setup.set_expanded(bool(name and not key))
                return self.say(why)
            try:
                save_choice(choice_file, spec)
            except OSError as e:
                self.say(f"The model choice is not saved: {e}")
            try:
                self.run = Run(command(text, mode, app), environment(os.environ, spec, name, key))
            except OSError as e:
                return self.say(f"Colleo could not start: {e}")
            self.go.set_sensitive(False)
            self.halt.set_sensitive(True)
            self.say("Starting...")
            GLib.unix_fd_add_full(
                GLib.PRIORITY_DEFAULT, self.run.fd, GLib.IOCondition.IN | GLib.IOCondition.HUP, self.ready
            )

        def ready(self, _fd, _condition):
            came = self.run.read()
            if came is None:
                self.ended()
                return GLib.SOURCE_REMOVE
            lines, question = came
            for line in lines:
                self.say(line)
            if question:
                self.question.set_text(question.split(" Press Enter to accept")[0])
                self.consent.set_reveal_child(True)
                self.present()
            return GLib.SOURCE_CONTINUE

        def answer(self, yes):
            if self.run and self.consent.get_reveal_child():
                self.consent.set_reveal_child(False)
                self.run.answer(yes)

        def stop(self):
            if self.run:
                run = self.run
                self.say("Stopping...")
                self.halt.set_sensitive(False)
                run.stop()
                GLib.timeout_add(STOP_GRACE_MS, lambda: run is self.run and run.kill())

        def ended(self):
            code = self.run.close()
            self.run = None
            self.consent.set_reveal_child(False)
            self.go.set_sensitive(True)
            self.halt.set_sensitive(False)
            self.say("Finished." if code == 0 else f"Ended with code {code}.")
            if self.closing:
                self.destroy()

        def close_window(self):
            """Closing the window stops the run first, then closes."""
            if not self.run:
                return False
            self.closing = True
            self.stop()
            return True

    app = Gtk.Application(application_id=APP_ID, flags=Gio.ApplicationFlags.DEFAULT_FLAGS)
    app.connect("activate", lambda a: (a.get_active_window() or Window(a)).present())
    return app.run([])


if __name__ == "__main__":
    sys.exit(main())
