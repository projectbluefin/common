from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).parent.parent
CUSTOM_COMMAND_MENU = (
    ROOT / "system_files/bluefin/etc/dconf/db/distro.d/04-bluefin-custom-command-menu"
)
EXTENSION_SCHEMA_XML = (
    ROOT
    / "system_files/bluefin/usr/share/gnome-shell/extensions"
    / "custom-command-list@storageb.github.com/schemas"
    / "org.gnome.shell.extensions.custom-command-list.gschema.xml"
)

EXPECTED_SECTION = "org/gnome/shell/extensions/custom-command-list"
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

_GVARIANT_MENU_TUPLE = re.compile(
    r"\(\s*'((?:[^'\\]|\\.)*)'\s*,\s*'((?:[^'\\]|\\.)*)'\s*,\s*'((?:[^'\\]|\\.)*)'\s*,\s*(true|false)\s*\)"
)


def _parse_menu_file(path: Path = CUSTOM_COMMAND_MENU):
    section = None
    settings: dict[str, str] = {}
    commands: dict[int, tuple[str, str, str, bool]] = {}

    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("[") and line.endswith("]"):
            assert section is None, f"Unexpected extra section in {path.name}: {line}"
            section = line[1:-1]
            continue
        assert section == EXPECTED_SECTION, (
            f"Expected [{EXPECTED_SECTION}] before keys in {path.name}, got [{section}]"
        )
        key, sep, value = line.partition("=")
        assert sep == "=", f"Expected key=value line in {path.name}: {raw!r}"
        key = key.strip()
        value = value.strip()
        assert key not in settings, f"Duplicate key {key!r} in {path.name}"
        settings[key] = value

        slot_match = re.fullmatch(r"command([1-9][0-9]?)", key)
        if slot_match:
            slot = int(slot_match.group(1))
            match = _GVARIANT_MENU_TUPLE.fullmatch(value)
            assert match, (
                f"Expected ('label', 'command', 'accel', bool) 4-tuple for {key} "
                f"in {path.name}: {raw!r}"
            )
            label, command, accel = (
                re.sub(r"\\(.)", r"\1", group) for group in match.group(1, 2, 3)
            )
            commands[slot] = (label, command, accel, match.group(4) == "true")

    assert section == EXPECTED_SECTION, f"Missing [{EXPECTED_SECTION}] in {path.name}"
    assert "command-order" in settings, f"Missing command-order in {path.name}"
    raw_order = settings["command-order"]
    assert raw_order.startswith("[") and raw_order.endswith("]"), (
        f"command-order must be a GVariant int array: {raw_order!r}"
    )
    order = [int(item.strip()) for item in raw_order[1:-1].split(",") if item.strip()]
    return settings, commands, order


def test_documentation_entry_opens_online_docs():
    """Slot 10 must open online docs via xdg-open so every edition (Bluefin,
    LTS, Dakota, Utah) works without host PDF paths or Flatpak overrides."""
    _, commands, order = _parse_menu_file()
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
    _, commands, order = _parse_menu_file()
    assert len(order) == len(set(order)), f"Duplicate slot in command-order: {order}"
    assert set(order) == set(commands), (
        f"command-order slots {sorted(order)} do not match defined commandN slots "
        f"{sorted(commands)}"
    )


def test_menu_keys_conform_to_extension_schema():
    """Guard against legacy non-schema keys (such as show-arrow=false)."""
    settings, _, _ = _parse_menu_file()
    valid_keys = KNOWN_NON_COMMAND_SCHEMA_KEYS | {f"command{i}" for i in range(1, 100)}
    if EXTENSION_SCHEMA_XML.is_file():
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
    _, commands, _ = _parse_menu_file()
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
