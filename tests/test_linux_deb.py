"""What the Ubuntu package installs (clients/linux/packaging/deb): the menu entry
GNOME's portal looks for, the command the app gives to the desktop, and the
colleague sandbox's helper with its AppArmor profile. Nothing is built here."""

import json
import re
from pathlib import Path

from colleo.team import lock_linux

LINUX = Path(__file__).resolve().parents[1] / "clients/linux"
DEB = LINUX / "packaging/deb"
BUILD = (LINUX / "packaging/build-deb.sh").read_text(encoding="utf-8")
APP_ID = "ai.colleo.app"


def test_the_menu_entry_has_the_app_id_the_portal_checks():
    # GNOME binds the Wayland stop shortcut only for an app id whose .desktop is installed.
    assert f'DEFAULT_APP_ID: &str = "{APP_ID}"' in (LINUX / "src/monitor.rs").read_text(encoding="utf-8")
    assert f'APP_ID = "{APP_ID}"' in (LINUX / "app/desktop.py").read_text(encoding="utf-8")
    entry = (DEB / f"{APP_ID}.desktop").read_text(encoding="utf-8")
    assert f"Icon={APP_ID}\n" in entry and f"StartupWMClass={APP_ID}\n" in entry
    assert re.findall("^Exec=(.*)$", entry, re.M) == ["colleo-app", "colleo-app --settings", "colleo-app --stop"]
    assert f"usr/share/applications/{APP_ID}.desktop" in BUILD


def test_the_command_the_stop_key_runs_is_installed():
    assert '"/usr/bin/colleo-app"' in (LINUX / "app/colleo_app.py").read_text(encoding="utf-8")
    assert "$STAGE/usr/bin/colleo-app" in BUILD and '"$LIB/app"' in BUILD
    assert "src/colleo/lang/*.json" in BUILD, "or the app speaks only English"
    # Isolated: nothing from the folder it starts in or the user's site-packages.
    assert "exec /usr/bin/python3 -I /usr/lib/colleo/app/colleo_app.py" in (DEB / "colleo-app").read_text(
        encoding="utf-8"
    )


def test_the_sandbox_helper_is_where_the_lock_and_the_profile_say():
    assert lock_linux.HELPER == "/usr/lib/colleo/lock"
    profile = (DEB / "colleo-lock").read_text(encoding="utf-8")
    assert f"profile colleo-lock {lock_linux.HELPER} flags=(unconfined)" in profile and "userns," in profile
    helper = (DEB / "lock").read_text(encoding="utf-8")
    assert "exec /usr/bin/bwrap --unshare-user --disable-userns " in helper, "no way to a second namespace"
    for script in ("postinst", "prerm"):
        assert "/etc/apparmor.d/colleo-lock" in (DEB / script).read_text(encoding="utf-8")
    assert "DEBIAN/conffiles" in BUILD


def test_the_browser_comes_with_what_controls_it_and_may_make_its_sandbox():
    profile = (DEB / "colleo-browser").read_text(encoding="utf-8")
    pins = json.loads((LINUX.parents[1] / "src/colleo/browser/pins.json").read_text(encoding="utf-8"))
    # The pinned program is a script that starts the browser itself, which is what the profile is for.
    program = pins["engine"]["files"]["linux-x64"]["program"].replace("/bin/", "/lib/ardia/")
    assert f"profile colleo-browser @{{HOME}}/.colleo/browser/engine-*/{program} flags=(unconfined)" in profile
    assert "userns," in profile
    for script in ("postinst", "prerm"):
        assert "/etc/apparmor.d/colleo-browser" in (DEB / script).read_text(encoding="utf-8")
    assert "for profile in colleo-lock colleo-browser" in BUILD
    assert "usr/lib/colleo" in BUILD and "$LIB/browse" in BUILD
    depends = re.search("^Depends: (.*)$", BUILD, re.M)[1]
    assert "xvfb" in depends and "unzip" in depends


def test_the_launcher_knows_every_command_the_app_gives_it():
    launcher = (LINUX / "packaging/AppRun").read_text(encoding="utf-8")
    known = set(re.findall(r"[\w-]+", " ".join(re.findall(r"^  ([\w| -]+)\) ", launcher, re.M))))
    asked = set()
    for f in (LINUX / "app").glob("*.py"):
        text = f.read_text(encoding="utf-8")
        asked |= set(re.findall(r'\[(?:self\.run|computer\.launcher|launcher)\(\), "([\w-]+)"', text))
    assert {"browser", "update"} <= asked, "the pattern above finds them"
    assert asked <= known
