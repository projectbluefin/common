import xml.etree.ElementTree as ET

from _dconf_menu import CUSTOM_COMMAND_MENU, ROOT, parse_dconf_menu

EXTENSION_SCHEMA_XML = (
    ROOT
    / "system_files/bluefin/usr/share/gnome-shell/extensions"
    / "custom-command-list@storageb.github.com/schemas"
    / "org.gnome.shell.extensions.custom-command-list.gschema.xml"
)

DOCUMENTATION_SLOT = 10
DOCUMENTATION_LABEL = "Documentation"
DOCUMENTATION_COMMAND = "xdg-open https://docs.projectbluefin.io/"

KNOWN_NON_COMMAND_SCHEMA_KEYS = {
    "menuoptions-setting",
    "menutitle-setting",
    "menuicon-setting",
    "menulocation-setting",
    "menuposition-setting",
    "refresh-enabled-setting",
    "command-order",
}


def test_documentation_entry_opens_online_docs():
    """Slot 10 must open online docs via xdg-open so every edition (Bluefin,
    LTS, Dakota, Utah) works without host PDF paths or Flatpak overrides."""
    _, commands, order = parse_dconf_menu()
    assert DOCUMENTATION_SLOT in commands, (
        f"slot {DOCUMENTATION_SLOT} is missing from {CUSTOM_COMMAND_MENU.name}"
    )
    assert DOCUMENTATION_SLOT in order, (
        f"slot {DOCUMENTATION_SLOT} must appear in command-order, got {order}"
    )
    label, command, _, enabled = commands[DOCUMENTATION_SLOT]
    assert label == DOCUMENTATION_LABEL
    assert command == DOCUMENTATION_COMMAND
    assert enabled is True


def test_command_order_matches_defined_command_slots():
    _, commands, order = parse_dconf_menu()
    assert len(order) == len(set(order)), f"Duplicate slot in command-order: {order}"
    assert set(order) == set(commands), (
        f"command-order slots {sorted(order)} do not match defined commandN slots "
        f"{sorted(commands)}"
    )


def test_menu_keys_conform_to_extension_schema():
    """Guard against legacy non-schema keys (such as show-arrow=false).

    CI checks out without submodules (.github/workflows/unit-tests.yml), so
    validation runs against KNOWN_NON_COMMAND_SCHEMA_KEYS (mirrored from the
    pinned custom-command-list@storageb.github.com submodule schema); when
    submodules are initialized locally, the GSettings XML is cross-checked too.
    """
    settings, _, _ = parse_dconf_menu()
    valid_keys = KNOWN_NON_COMMAND_SCHEMA_KEYS | {f"command{i}" for i in range(1, 100)}
    if EXTENSION_SCHEMA_XML.is_file():  # submodule; absent unless checked out with submodules
        tree = ET.parse(EXTENSION_SCHEMA_XML)
        schema_keys = {
            elem.attrib["name"]
            for elem in tree.findall(".//schema[@id='org.gnome.shell.extensions.custom-command-list']/key")
        }
        assert schema_keys == valid_keys

    unknown = sorted(set(settings) - valid_keys)
    assert unknown == [], (
        f"{CUSTOM_COMMAND_MENU.name} defines keys not in custom-command-list schema: {unknown}"
    )


def test_menu_entries_avoid_edition_specific_helpers_and_bare_flatpak():
    """Every menu command must work across all editions and follow dconf-consistency."""
    _, commands, _ = parse_dconf_menu()
    assert commands[3][:2] == (
        "System Monitor",
        "/usr/bin/flatpak run io.missioncenter.MissionCenter",
    )
    for slot, (label, command, _, _) in sorted(commands.items()):
        assert "bluefin.pdf" not in command, (
            f"command{slot} ({label}) still depends on host bluefin.pdf: {command!r}"
        )
        assert "missioncenter-helper" not in command, (
            f"command{slot} ({label}) still references classic-only missioncenter-helper"
        )
        assert not command.startswith("flatpak "), (
            f"command{slot} ({label}) must invoke /usr/bin/flatpak rather than bare flatpak: {command!r}"
        )
