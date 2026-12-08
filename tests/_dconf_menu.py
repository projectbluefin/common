"""Shared parser for the custom-command-list dconf menu file in tests/."""

from pathlib import Path
import re

ROOT = Path(__file__).parent.parent
CUSTOM_COMMAND_MENU = (
    ROOT / "system_files/bluefin/etc/dconf/db/distro.d/04-bluefin-custom-command-menu"
)
EXPECTED_SECTION = "org/gnome/shell/extensions/custom-command-list"

GVARIANT_MENU_TUPLE = re.compile(
    r"\(\s*'((?:[^'\\]|\\.)*)'\s*,\s*'((?:[^'\\]|\\.)*)'\s*,\s*'((?:[^'\\]|\\.)*)'\s*,\s*(true|false)\s*\)"
)
_COMMAND_SLOT_KEY = re.compile(r"command([1-9][0-9]?)")


def parse_dconf_menu(
    path: Path = CUSTOM_COMMAND_MENU,
    *,
    require_section: bool = True,
) -> tuple[dict[str, str], dict[int, tuple[str, str, str, bool]], list[int]]:
    """Parse a dconf custom-command-list file into (settings, commands, order).

    The menu uses single-quoted GVariant strings and unquoted integers; each
    commandN value has the 4-tuple shape (label, command, accelerator, enabled).
    """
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
            assert section == EXPECTED_SECTION, (
                f"Expected [{EXPECTED_SECTION}] in {path.name}, got [{section}]"
            )
            continue
        if require_section:
            assert section == EXPECTED_SECTION, (
                f"Expected [{EXPECTED_SECTION}] before keys in {path.name}, got [{section}]"
            )
        key, sep, value = line.partition("=")
        assert sep == "=", f"Expected key=value line in {path.name}: {raw!r}"
        key = key.strip()
        value = value.strip()
        assert key not in settings, f"Duplicate key {key!r} in {path.name}"
        settings[key] = value

        slot_match = _COMMAND_SLOT_KEY.fullmatch(key)
        if slot_match:
            slot = int(slot_match.group(1))
            assert value.startswith("(") and value.endswith(")"), (
                f"Unexpected tuple syntax for {key} in {path.name}: {raw!r}"
            )
            match = GVARIANT_MENU_TUPLE.fullmatch(value)
            assert match, (
                f"Expected ('label', 'command', 'accel', bool) 4-tuple for {key} "
                f"in {path.name}: {raw!r}"
            )
            label, command, accel = (
                re.sub(r"\\(.)", r"\1", group) for group in match.group(1, 2, 3)
            )
            commands[slot] = (label, command, accel, match.group(4) == "true")

    if require_section:
        assert section == EXPECTED_SECTION, f"Missing [{EXPECTED_SECTION}] in {path.name}"
    assert "command-order" in settings, f"Missing command-order in {path.name}"
    raw_order = settings["command-order"]
    assert raw_order.startswith("[") and raw_order.endswith("]"), (
        f"command-order must be a GVariant int array: {raw_order!r}"
    )
    order = [int(item.strip()) for item in raw_order[1:-1].split(",") if item.strip()]
    return settings, commands, order


def parse_custom_command_menu(
    path: Path = CUSTOM_COMMAND_MENU,
) -> tuple[dict[int, tuple[str, str, str, bool]], list[int]]:
    """Return (commands, order) for a dconf menu file or synthetic snippet."""
    _, commands, order = parse_dconf_menu(path, require_section=False)
    return commands, order
