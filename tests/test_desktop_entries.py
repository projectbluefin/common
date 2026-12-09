"""Regression checks for desktop entries shipped by common.

desktop-file-validate reports an error when a string-list value does not end
with a semicolon, and the E2E suite counts those errors.
"""

import re
from pathlib import Path

ROOT = Path(__file__).parent.parent
DESKTOP_FILES = sorted(ROOT.glob("system_files/**/usr/share/applications/*.desktop"))
DOCUMENTATION_DESKTOP = (
    ROOT / "system_files/bluefin/usr/share/applications/documentation.desktop"
)
LIST_KEY = re.compile(
    r"^(Keywords|Categories|MimeType|OnlyShowIn|NotShowIn|Actions|Implements)"
    r"(\[[^\]]*\])?\s*=(.*)$"
)


def test_desktop_files_found():
    assert DESKTOP_FILES


def test_string_list_keys_end_with_semicolon():
    problems = []
    for path in DESKTOP_FILES:
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if line.lstrip().startswith("#"):
                continue
            match = LIST_KEY.match(line)
            if match and match.group(3).strip() and not match.group(3).rstrip().endswith(";"):
                problems.append(f"{path.relative_to(ROOT)}:{lineno}: {line}")
    assert not problems, "string lists must end with ';':\n" + "\n".join(problems)


def _desktop_value(path: Path, key: str) -> str:
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith(f"{key}="):
            return line[len(key) + 1:]
    raise AssertionError(f"{key}= missing from {path.name}")


def test_documentation_launcher_opens_online_docs():
    # The local PDF (org.gnome.Papers /usr/share/doc/bluefin/bluefin.pdf) is
    # not shipped in any image, so the app-grid launcher must open the online
    # documentation instead. See projectbluefin/common#1848.
    assert _desktop_value(DOCUMENTATION_DESKTOP, "Exec") == \
        "xdg-open https://docs.projectbluefin.io/"
    assert "/usr/share/doc/" not in DOCUMENTATION_DESKTOP.read_text(encoding="utf-8")
