#!/usr/bin/env python3
"""Prune unmaintained Flatpak and Homebrew entries from shipped Brewfiles.

A scheduled workflow (proposed as
.github/workflows/prune-unmaintained.yml) would run this monthly and open
a PR for human review; nothing merges itself.

Prune signals (objective upstream state, not dormancy judgement):
- Flatpak: Flathub appstream returns 404 (delisted), `is_eol: true`, or the
  app ID is present in Flathub's /eol/message map.
- brew/cask (unqualified names only): the Homebrew API says the package is
  disabled. Deprecated-but-installable packages are reported, not removed.

Deliberately NOT prune signals:
- brew/cask 404s: formulae.brew.sh only covers homebrew/core and
  homebrew/cask, and installable aliases/keg-only names (nvim, kubectl)
  404 there too. Existence of brew entries is covered by the networked
  scripts/validate-brewfiles.sh, which uses a real brew.
- Tap-qualified brew/cask names (user/repo/name): no authoritative API.
- Slow upstream activity: a human call, flagged in reviews, not automation.

Any unexpected HTTP status, network failure, or malformed payload aborts
the run and writes nothing (fail closed, like refresh-featured-apps.py).
"""
import argparse
import http.client
import json
import re
import sys
import time
import urllib.error
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SCAN_ROOT = ROOT / "system_files"

FLATHUB = "https://flathub.org/api/v2"
HOMEBREW_API = "https://formulae.brew.sh/api"

ENTRY_RE = re.compile(r"""^\s*(flatpak|brew|cask)\s+(?:"([^"]+)"|'([^']+)')""")

USER_AGENT = "projectbluefin-common-prune-unmaintained"
TRANSIENT_HTTP_STATUSES = {429, 500, 502, 503, 504}
RETRY_BACKOFF_SECONDS = (2, 8)
REQUEST_TIMEOUT_SECONDS = 30
# Catastrophe guard: an API inversion must not gut the Brewfiles. Only
# fires at scale — a one-line Brewfile legitimately pruning its only entry
# is fine (and every automated PR is human-reviewed anyway).
MAX_REMOVAL_FRACTION = 0.5
MIN_GUARDED_REMOVALS = 10


class Abort(Exception):
    """A source or safety check failed; nothing is written."""


def http_get(url):
    """GET url, returning (status, text). Retries transient failures only.

    A non-transient HTTP status (e.g. 404) is returned to the caller, whose
    verdict logic decides what it means; network failure aborts.
    """
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    for attempt in range(len(RETRY_BACKOFF_SECONDS) + 1):
        try:
            with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT_SECONDS) as resp:
                return resp.status, resp.read().decode("utf-8")
        except urllib.error.HTTPError as e:
            if e.code not in TRANSIENT_HTTP_STATUSES:
                return e.code, ""
            err = e
        except (urllib.error.URLError, TimeoutError, http.client.HTTPException) as e:
            err = e
        if attempt < len(RETRY_BACKOFF_SECONDS):
            time.sleep(RETRY_BACKOFF_SECONDS[attempt])
    raise Abort(f"{url}: {err} (gave up after {attempt + 1} attempts)")


def fetch_json(fetch, url, expect):
    """fetch(url) parsed as JSON of the expected type; anything else aborts."""
    status, text = fetch(url)
    if status != 200:
        raise Abort(f"{url}: expected HTTP 200, got {status}")
    try:
        data = json.loads(text)
    except json.JSONDecodeError as e:
        raise Abort(f"{url}: not JSON (HTML error page?): {text[:80]!r}") from e
    if not isinstance(data, expect):
        raise Abort(f"{url}: expected JSON {expect.__name__}, got {type(data).__name__}")
    return data


def collect_entries(root):
    """{path: [(kind, name), ...]} for every *.Brewfile under root, sorted."""
    if not root.is_dir():
        raise Abort(f"scan root {root} is not a directory")
    files = sorted(p for p in root.rglob("*.Brewfile") if p.is_file())
    if not files:
        raise Abort(f"no *.Brewfile files under {root}")
    entries = {}
    for path in files:
        found = []
        for line in path.read_text(encoding="utf-8").splitlines():
            m = ENTRY_RE.match(line)
            if m:
                found.append((m.group(1), m.group(2) or m.group(3)))
        entries[path] = found
    return entries


def load_eol_messages(fetch):
    """{app_id: message} from Flathub's EOL map. Aborts on a malformed map."""
    messages = fetch_json(fetch, f"{FLATHUB}/eol/message", dict)
    if not all(isinstance(k, str) and isinstance(v, str) for k, v in messages.items()):
        raise Abort("Flathub /eol/message: expected a string-to-string map")
    return messages


def flatpak_reason(fetch, app_id, eol_messages):
    """Prune reason for a flatpak ID, or None if Flathub still lists it live."""
    status, text = fetch(f"{FLATHUB}/appstream/{app_id}")
    message = eol_messages.get(app_id)
    if status == 404:
        reason = "delisted from Flathub (appstream 404)"
        return f"{reason}: {message}" if message else reason
    if status != 200:
        raise Abort(f"{FLATHUB}/appstream/{app_id}: HTTP {status}")
    try:
        app = json.loads(text)
    except json.JSONDecodeError as e:
        raise Abort(f"{FLATHUB}/appstream/{app_id}: not JSON") from e
    if not isinstance(app, dict):
        raise Abort(f"{FLATHUB}/appstream/{app_id}: expected a JSON object")
    if app.get("is_eol") is True:
        reason = "marked end-of-life by Flathub (is_eol)"
        return f"{reason}: {message}" if message else reason
    if message:
        return f"listed in Flathub's EOL map: {message}"
    return None


def brew_verdict(fetch, kind, name, today):
    """(prune_reason, deprecated_reason) for an unqualified brew/cask name.

    404 keeps the entry: aliases and keg-only formulae (nvim, kubectl) are
    installable yet absent from formulae.brew.sh. Only an explicit
    `disabled` from the API prunes; past-date `deprecated` is reported.
    """
    api_kind = "formula" if kind == "brew" else "cask"
    url = f"{HOMEBREW_API}/{api_kind}/{name}.json"
    status, text = fetch(url)
    if status == 404:
        return None, None
    if status != 200:
        raise Abort(f"{url}: HTTP {status}")
    try:
        pkg = json.loads(text)
    except json.JSONDecodeError as e:
        raise Abort(f"{url}: not JSON") from e
    if not isinstance(pkg, dict):
        raise Abort(f"{url}: expected a JSON object")
    identity = pkg.get("name") if kind == "brew" else pkg.get("token")
    if identity is not None and identity != name:
        raise Abort(f"{url}: API returned {identity!r} for {name!r}")
    if pkg.get("disabled") is True:
        since = pkg.get("disable_date")
        return (f"disabled upstream" + (f" since {since}" if since else ""), None)
    if pkg.get("deprecated") is True:
        since = pkg.get("deprecation_date")
        if since and str(since) <= today.isoformat():
            return None, f"deprecated upstream since {since}"
    return None, None


def plan(root, fetch, today):
    """(removals, deprecated, checked) without touching disk.

    removals: {path: [(kind, name, reason)]}; deprecated: [(kind, name,
    reason)]; checked: number of distinct entries actually verified.
    """
    entries = collect_entries(root)
    by_entry = {}
    for path, found in entries.items():
        for kind, name in found:
            by_entry.setdefault((kind, name), []).append(path)

    eol_messages = load_eol_messages(fetch)
    reasons = {}  # (kind, name) -> prune reason
    deprecated = []
    checked = 0
    for (kind, name), paths in sorted(by_entry.items()):
        if kind == "flatpak":
            checked += 1
            reason = flatpak_reason(fetch, name, eol_messages)
            if reason:
                reasons[(kind, name)] = reason
        elif "/" in name:
            continue  # tap-qualified: formulae.brew.sh has no data; see docstring
        else:
            checked += 1
            reason, depr = brew_verdict(fetch, kind, name, today)
            if reason:
                reasons[(kind, name)] = reason
            elif depr:
                deprecated.append((kind, name, depr))

    if checked == 0:
        raise Abort("no entries were checked; refusing to trust an empty scan")
    if len(reasons) >= MIN_GUARDED_REMOVALS and len(reasons) > checked * MAX_REMOVAL_FRACTION:
        raise Abort(
            f"safety guard: {len(reasons)} of {checked} checked entries look "
            f"unmaintained; refusing to remove more than half in one run"
        )

    removals = {}
    for (kind, name), reason in sorted(reasons.items()):
        for path in by_entry[(kind, name)]:
            removals.setdefault(path, []).append((kind, name, reason))
    return removals, deprecated, checked


def rewrite(path, drop):
    """New text for path with the drop {(kind, name)} lines removed.

    Raises Abort unless every planned entry is found exactly as collected.
    """
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    kept, removed = [], set()
    for i, line in enumerate(lines):
        m = ENTRY_RE.match(line)
        key = (m.group(1), m.group(2) or m.group(3)) if m else None
        if key is not None and key in drop:
            removed.add(key)
            nxt = lines[i + 1] if i + 1 < len(lines) else ""
            # Drop a heading comment that described only this entry: it
            # sits directly above the entry, is preceded by a blank line
            # (or file start), and the entry is followed by a blank line
            # or EOF. Group headings (comment directly above a comment)
            # and headings followed by a kept entry stay.
            if kept and kept[-1].lstrip().startswith("#") and not nxt.strip():
                if len(kept) < 2 or not kept[-2].strip():
                    kept.pop()
                    if kept and not kept[-1].strip():
                        kept.pop()
            continue
        kept.append(line)
    missing = drop - removed
    if missing:
        raise Abort(f"{path}: planned entries not found: {sorted(missing)}")
    return "".join(kept)


def apply_removals(removals):
    """Write every planned removal; all texts are computed before any write."""
    texts = {
        path: rewrite(path, {(kind, name) for kind, name, _ in items})
        for path, items in removals.items()
    }
    for path, text in texts.items():
        path.write_text(text, encoding="utf-8")


def _rel(path):
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def render_report(removals, deprecated, checked, fetched_at):
    """Markdown PR body for the prune."""
    total = sum(len(items) for items in removals.values())
    out = [
        "## What does this change?",
        "",
        f"Automated prune run at {fetched_at}: {checked} entries checked, "
        f"{total} unmaintained entries removed from shipped Brewfiles.",
        "",
        "Flatpaks are removed when Flathub delists them or marks them "
        "end-of-life. Brew formulae/casks are removed only when Homebrew "
        "reports them disabled. Deprecated-but-installable packages are "
        "listed below for a human decision and are not removed.",
        "",
    ]
    if not total:
        out += ["No unmaintained entries found in this run.", ""]
    for path in sorted(removals):
        out += [f"### `{_rel(path)}`", ""]
        out += [f"- `{kind} \"{name}\"` — {reason}" for kind, name, reason in removals[path]]
        out.append("")
    if deprecated:
        out += ["## Deprecated upstream (not removed)", ""]
        out += [f"- `{kind} \"{name}\"` — {reason}" for kind, name, reason in deprecated]
        out.append("")
    out += [
        "## How this PR merges",
        "",
        "Opened by the monthly prune-unmaintained workflow for human review. "
        "Prow requests two reviews from `OWNERS`; a non-author reviewer "
        "comments `/lgtm`, an `OWNERS` approver comments `/approve`, and "
        "Common also needs 2 approving GitHub reviews with green checks "
        "before the merge queue lands it.",
        "",
    ]
    return "\n".join(out)


def main(argv=None, fetch=http_get, today=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", type=Path, default=DEFAULT_SCAN_ROOT,
                    help="directory to scan for *.Brewfile files")
    ap.add_argument("--report", type=Path,
                    help="write the markdown PR body here")
    ap.add_argument("--dry-run", action="store_true",
                    help="report what would be removed without writing")
    args = ap.parse_args(argv)
    today = today or date.today()
    try:
        removals, deprecated, checked = plan(args.root, fetch, today)
        fetched_at = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        report = render_report(removals, deprecated, checked, fetched_at)
        if removals and not args.dry_run:
            apply_removals(removals)
    except Abort as e:
        print(f"prune-unmaintained: {e}", file=sys.stderr)
        return 1
    if args.report:
        args.report.write_text(report, encoding="utf-8")
    print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
