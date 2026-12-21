"""Regression checks for the GNOME app-folder lists shipped by common.

GNOME matches the ``apps`` and ``excluded-apps`` keys of an app folder against
desktop file IDs, so an entry without the ``.desktop`` suffix never matches
and the app is left out of its folder.
"""

import ast
import re
from pathlib import Path

ROOT = Path(__file__).parent.parent
FOLDER_FILES = sorted(ROOT.glob("system_files/**/etc/dconf/db/distro.d/*folders*"))
APP_LIST_KEY = re.compile(r"^(apps|excluded-apps)\s*=\s*(\[.*\])\s*$")


def test_folder_files_found():
    assert FOLDER_FILES


def test_app_folder_entries_are_desktop_ids():
    problems = []
    for path in FOLDER_FILES:
        for lineno, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            match = APP_LIST_KEY.match(line.strip())
            if not match:
                continue
            for entry in ast.literal_eval(match.group(2)):
                if not entry.endswith(".desktop"):
                    problems.append(f"{path.relative_to(ROOT)}:{lineno}: {entry!r}")
    assert not problems, "app-folder entries must end with '.desktop':\n" + "\n".join(problems)
