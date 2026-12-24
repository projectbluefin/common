"""Every curl download in the Containerfile must retry transient failures."""

import re
from pathlib import Path

CONTAINERFILE = Path(__file__).resolve().parents[1] / "Containerfile"
RETRY_FLAGS = ("--retry ", "--retry-all-errors", "--retry-delay ")
# curl in command position only, so `apk add curl` is not a download.
CURL = re.compile(r"^\s*(?:(?:RUN|do|then|else)\s+)*curl\s")


def test_every_curl_download_retries():
    lines = CONTAINERFILE.read_text(encoding="utf-8").splitlines()
    text = "\n".join(line for line in lines if not line.lstrip().startswith("#"))
    commands = re.split(r"[;&|()\n]+", text.replace("\\\n", " "))
    downloads = [command.strip() for command in commands if CURL.match(command)]

    assert downloads, "no curl downloads found in Containerfile"
    missing = [c for c in downloads if not all(flag in c for flag in RETRY_FLAGS)]
    assert not missing, f"curl downloads without retry flags: {missing}"
