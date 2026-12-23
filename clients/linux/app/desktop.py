"""What this desktop offers: its permissions, its stop key, starting at login."""

import os
import shutil
import subprocess
from pathlib import Path

APP_ID = "ai.colleo.app"
STOP_KEY = "<Control><Alt>Escape"
MEDIA_KEYS = "org.gnome.settings-daemon.plugins.media-keys"
CUSTOM = "/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/"
SLOTS = {"stop": "colleo-stop", "open": "colleo-open"}


def wayland(env=os.environ):
    return env.get("XDG_SESSION_TYPE") == "wayland" or bool(env.get("WAYLAND_DISPLAY"))


def gnome(env=os.environ):
    return "GNOME" in env.get("XDG_CURRENT_DESKTOP", "").upper().split(":")


def accelerator(keys):
    """ctrl+alt+space as GNOME writes it: <Control><Alt>space."""
    *mods, key = keys.split("+")
    names = {"ctrl": "<Control>", "alt": "<Alt>", "shift": "<Shift>", "super": "<Super>"}
    return "".join(names[m] for m in mods) + key


class Desktop:
    def __init__(self, gio, command):
        self.gio, self.command = gio, command
        self.portal_shortcuts = self._portal_has("GlobalShortcuts") if wayland() else True

    def _portal_has(self, name):
        try:
            bus = self.gio.bus_get_sync(self.gio.BusType.SESSION, None)
            proxy = self.gio.DBusProxy.new_sync(
                bus, 0, None, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                "org.freedesktop.portal." + name, None,
            )  # fmt: skip
            return proxy.get_cached_property("version") is not None
        except Exception:  # noqa: BLE001 - no bus, no portal: not offered
            return False

    # ---- the stop key, for a Wayland desktop that lets no app watch for Esc

    @property
    def needs_stop_key(self):
        return not self.portal_shortcuts

    def _schema(self):
        source = self.gio.SettingsSchemaSource.get_default()
        return gnome() and source and source.lookup(MEDIA_KEYS, True) is not None

    @property
    def stop_key(self):
        """Whether the system shortcut that stops Colleo is there."""
        if not self.needs_stop_key or not self._schema():
            return False
        paths = self.gio.Settings.new(MEDIA_KEYS).get_strv("custom-keybindings")
        return CUSTOM + SLOTS["stop"] + "/" in paths

    def bind(self, slot, name, keys, option):
        """Add one of the user's own custom shortcuts, as Settings > Keyboard does. They can change or remove it there."""
        path = CUSTOM + SLOTS[slot] + "/"
        entry = self.gio.Settings.new_with_path(MEDIA_KEYS + ".custom-keybinding", path)
        entry.set_string("name", name)
        entry.set_string("command", f"{self.command} {option}")
        entry.set_string("binding", keys)
        root = self.gio.Settings.new(MEDIA_KEYS)
        paths = root.get_strv("custom-keybindings")
        if path not in paths:
            root.set_strv("custom-keybindings", [*paths, path])
        self.gio.Settings.sync()

    def install_stop_key(self, open_keys):
        if self._schema():
            self.bind("stop", "Stop Colleo", STOP_KEY, "--stop")
            if open_keys:
                self.bind("open", "Open Colleo", accelerator(open_keys), "--open")

    # ---- what Colleo may do here

    def _apps_readable(self):
        source = self.gio.SettingsSchemaSource.get_default()
        name = "org.gnome.desktop.interface"
        if not source or source.lookup(name, True) is None:
            return True
        return self.gio.Settings.new(name).get_boolean("toolkit-accessibility")

    def allow_apps(self):
        self.gio.Settings.new("org.gnome.desktop.interface").set_boolean("toolkit-accessibility", True)

    def permissions(self, microphones, words):
        w = words
        rows = [
            {
                "id": "apps", "name": w("Press buttons and type"), "ok": self._apps_readable(),
                "act": None if self._apps_readable() else "Allow",
                "why": w("Press buttons and type for you. Stops the moment you touch the mouse."),
            },
            {
                "id": "screen", "name": w("Screen Recording"), "ok": True, "act": None,
                "why": w("Ubuntu asks you what to share each time Colleo connects.")
                if wayland() else w("See your screen, so it knows where to click."),
            },
            {
                "id": "microphone", "name": w("Microphone"), "ok": bool(microphones), "act": "Open Settings",
                "why": w("Hear you while you hold the talk keys."),
            },
        ]  # fmt: skip
        if self.needs_stop_key:
            has = self.stop_key
            why = "Ctrl + Alt + Esc stops everything. Colleo adds it to your keyboard shortcuts; without it, it only plans and points."
            rows.append(
                {"id": "stop", "name": w("Stop shortcut"), "ok": has, "why": w(why), "act": None if has else "Allow"}
            )
        return rows

    # ---- start at login

    @property
    def autostart(self):
        base = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
        return base / "autostart" / f"{APP_ID}.desktop"

    def login(self, on):
        if not on:
            return self.autostart.unlink(missing_ok=True)
        self.autostart.parent.mkdir(parents=True, exist_ok=True)
        self.autostart.write_text(
            "[Desktop Entry]\nType=Application\nName=Colleo\n"
            f"Exec={self.command} --background\nIcon={APP_ID}\nX-GNOME-Autostart-enabled=true\n",
            encoding="utf-8",
        )


def qr(text):
    """The code as rows of "#" and " ", or None without the `qrencode` tool."""
    if not shutil.which("qrencode"):
        return None
    done = subprocess.run(
        ["qrencode", "-t", "ASCII", "-m", "1", "-o", "-", text], capture_output=True, text=True, timeout=5
    )
    # Two characters wide and one high for each square.
    return [row[::2] for row in done.stdout.splitlines()] or None
