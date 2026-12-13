"""Logo-menu Documentation entry must open the bundled PDF from the Papers sandbox."""

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CUSTOM_COMMAND_MENU = (
    ROOT / "system_files/bluefin/etc/dconf/db/distro.d/04-bluefin-custom-command-menu"
)


def test_documentation_menu_entry_forwards_bundled_pdf():
    """Papers ships as a Flatpak whose sandbox cannot see the host's
    /usr/share/doc, and flatpak rejects --filesystem grants under /usr
    ("Path /usr is reserved by Flatpak"). With --file-forwarding and @@
    markers, flatpak run exports just the bundled PDF through the document
    portal. The slot stays command10 because user-layer overrides are keyed
    by slot. See projectbluefin/dakota#2055."""
    line = next(
        raw
        for raw in CUSTOM_COMMAND_MENU.read_text(encoding="utf-8").splitlines()
        if raw.startswith("command10=")
    )
    assert line.startswith("command10=('Documentation', "), line
    assert (
        "flatpak run --file-forwarding org.gnome.Papers "
        "@@ /usr/share/doc/bluefin/bluefin.pdf @@" in line
    ), line
