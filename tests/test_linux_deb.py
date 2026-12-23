"""What the Ubuntu package installs (clients/linux/packaging/deb): the menu entry
GNOME's portal looks for, the command the app gives to the desktop, and the
colleague sandbox's helper with its AppArmor profile. Nothing is built here."""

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
