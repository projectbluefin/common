from pathlib import Path
import configparser
import re

ROOT = Path(__file__).parent.parent
PREINSTALL_DIR = ROOT / "system_files/bluefin/usr/share/flatpak/preinstall.d"
SYSTEM_FLATPAKS_BREWFILE = (
    ROOT / "system_files/bluefin/usr/share/ublue-os/homebrew/system-flatpaks.Brewfile"
)

EXPECTED_APPS = {
    "be.alexandervanhee.gradia",
    "com.github.PintaProject.Pinta",
    "com.mattjakeman.ExtensionManager",
    "com.ranfdev.DistroShelf",
    "io.github.flattool.Ignition",
    "io.github.kolunmi.Bazaar",
    "io.missioncenter.MissionCenter",
    "org.gnome.Calculator",
    "org.gnome.Calendar",
    "org.gnome.Characters",
    "org.gnome.Connections",
    "org.gnome.Contacts",
    "org.gnome.DejaDup",
    "org.gnome.FileRoller",
    "org.gnome.Firmware",
    "org.gnome.Logs",
    "org.gnome.Loupe",
    "org.gnome.Maps",
    "org.gnome.NautilusPreviewer",
    "org.gnome.Papers",
    "org.gnome.Showtime",
    "org.gnome.Snapshot",
    "org.gnome.Decibels",
    "org.gnome.TextEditor",
    "org.gnome.Weather",
    "org.gnome.baobab",
    "org.gnome.clocks",
    "org.gnome.font-viewer",
    "org.mozilla.firefox",
}

EXPECTED_RUNTIMES = {
    "org.gtk.Gtk3theme.adw-gtk3",
    "org.gtk.Gtk3theme.adw-gtk3-dark",
}


def _preinstalls():
    """Map every [Flatpak Preinstall NAME] group to (path, parsed section)."""
    entries = {}
    for path in sorted(PREINSTALL_DIR.glob("*.preinstall")):
        cp = configparser.ConfigParser(interpolation=None)
        cp.read(path, encoding="utf-8")
        sections = cp.sections()
        assert len(sections) == 1, f"{path.name}: expected 1 section, found {len(sections)}"
        section = sections[0]
        assert section.startswith(
            "Flatpak Preinstall "
        ), f"Unexpected section in {path.name}: {section}"
        app_id = section.removeprefix("Flatpak Preinstall ")
        assert re.fullmatch(
            r"[A-Za-z0-9_.-]+\.[A-Za-z0-9_.-]+", app_id
        ), f"Invalid app id in {path.name}: {app_id}"
        assert app_id not in entries, f"Duplicate preinstall for {app_id}"
        entries[app_id] = (path, cp[section])
    return entries


def test_preinstall_dir_exists():
    assert PREINSTALL_DIR.is_dir(), f"Missing directory: {PREINSTALL_DIR}"


def test_expected_entries_are_preinstalled():
    entries = _preinstalls()
    expected = EXPECTED_APPS | EXPECTED_RUNTIMES
    assert set(entries) == expected, (
        f"Mismatch — missing: {sorted(expected - set(entries))}, "
        f"extra: {sorted(set(entries) - expected)}"
    )


def test_preinstall_filenames():
    entries = _preinstalls()
    for app_id, (path, _) in entries.items():
        expected_name = (
            "bazaar.preinstall"
            if app_id == "io.github.kolunmi.Bazaar"
            else f"{app_id}.preinstall"
        )
        assert path.name == expected_name, f"{app_id}: expected {expected_name}, got {path.name}"


def test_preinstall_metadata():
    entries = _preinstalls()
    for app_id, (_, section) in entries.items():
        assert (
            section.get("CollectionID") == "org.flathub.Stable"
        ), f"{app_id}: CollectionID must be org.flathub.Stable (Flathub DeployCollectionID)"
        if app_id in EXPECTED_RUNTIMES:
            assert section.get("Branch") == "3.22", f"{app_id}: runtime Branch must be 3.22"
            assert (
                section.getboolean("IsRuntime") is True
            ), f"{app_id}: IsRuntime must be true for runtimes"
        else:
            assert section.get("Branch") == "stable", f"{app_id}: Branch must be stable"
            assert (
                section.getboolean("IsRuntime") is False
            ), f"{app_id}: IsRuntime must be false for applications"


def test_preinstall_matches_deprecated_brewfile_during_transition():
    entries = _preinstalls()
    brewfile_ids = set(
        re.findall(
            r'^flatpak "([^"]+)"',
            SYSTEM_FLATPAKS_BREWFILE.read_text(encoding="utf-8"),
            re.M,
        )
    )
    assert set(entries) == brewfile_ids
