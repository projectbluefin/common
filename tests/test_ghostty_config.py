"""Regression checks for the shared Ghostty skeleton configuration."""

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GHOSTTY_CONFIG = ROOT / "system_files/shared/etc/skel/.config/ghostty/config.ghostty"


def _parse_entries(text: str) -> list[tuple[int, str, str]]:
    entries: list[tuple[int, str, str]] = []
    for lineno, raw_line in enumerate(text.splitlines(), 1):
        stripped = raw_line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        assert "=" in raw_line, f"{GHOSTTY_CONFIG.relative_to(ROOT)}:{lineno}: missing '=' in {raw_line!r}"
        key, value = raw_line.split("=", 1)
        key = key.strip()
        value = value.strip()
        assert key, f"{GHOSTTY_CONFIG.relative_to(ROOT)}:{lineno}: empty key"
        assert value, f"{GHOSTTY_CONFIG.relative_to(ROOT)}:{lineno}: empty value for {key!r}"
        entries.append((lineno, key, value))
    return entries


def test_ghostty_skel_config_exists() -> None:
    assert GHOSTTY_CONFIG.is_file()


def test_ghostty_follows_desktop_light_dark_theme() -> None:
    text = GHOSTTY_CONFIG.read_text(encoding="utf-8")
    entries = _parse_entries(text)
    themes = [value for _, key, value in entries if key == "theme"]
    assert themes == ["light:Catppuccin Latte,dark:Catppuccin Mocha"]


def test_ghostty_headerbar_tracks_theme() -> None:
    text = GHOSTTY_CONFIG.read_text(encoding="utf-8")
    entries = _parse_entries(text)
    window_themes = [value for _, key, value in entries if key == "window-theme"]
    assert window_themes == ["ghostty"]


def test_ghostty_config_has_no_stale_dakota_patch_header() -> None:
    text = GHOSTTY_CONFIG.read_text(encoding="utf-8")
    assert "0002-ghostty-dual-theme.patch" not in text
