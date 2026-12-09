"""Regression checks for desktop entries shipped by common.

desktop-file-validate reports an error when a string-list value does not end
with a semicolon, and the E2E suite counts those errors.
"""

import re
from pathlib import Path

ROOT = Path(__file__).parent.parent
DESKTOP_FILES = sorted(ROOT.glob("system_files/**/usr/share/applications/*.desktop"))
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


def test_documentation_launcher_grants_doc_dir_access():
    """Papers ships as a Flatpak whose sandbox cannot see the host's
    /usr/share/doc (Flathub finish-args grant only home, /media and
    /run/media read-only), so the launcher must grant read-only access to
    Bluefin's bundled PDF or it opens nothing. Dakota patches the same
    --filesystem override into its builds (elements/bluefin/common.bst)."""
    entry = ROOT / "system_files/bluefin/usr/share/applications/documentation.desktop"
    exec_line = next(
        line
        for line in entry.read_text(encoding="utf-8").splitlines()
        if line.startswith("Exec=")
    )
    assert "--filesystem=/usr/share/doc/bluefin:ro" in exec_line, exec_line
