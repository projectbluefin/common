"""Tests for scripts/prune-unmaintained.py. Offline: every source is a fake fetch."""

import importlib.util
import json
from datetime import date
from pathlib import Path

import pytest

ROOT = Path(__file__).parent.parent
SCRIPT_PATH = ROOT / "scripts/prune-unmaintained.py"

TODAY = date(2026, 12, 14)


def _load_module():
    spec = importlib.util.spec_from_file_location("prune_unmaintained", SCRIPT_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


m = _load_module()


class FakeFetch:
    """Maps URL -> (status, payload). Unmapped URLs fail the test loudly."""

    def __init__(self, routes):
        self.routes = routes
        self.calls = []

    def __call__(self, url):
        self.calls.append(url)
        assert url in self.routes, f"unexpected fetch: {url}"
        status, payload = self.routes[url]
        text = payload if isinstance(payload, str) else json.dumps(payload)
        return status, text


def appstream(app_id, **extra):
    return (extra.pop("status", 200), {"id": app_id, **extra})


def routes_for(tmp_brewfile, *, eol=None, apps=None, pkgs=None):
    routes = {f"{m.FLATHUB}/eol/message": (200, eol or {})}
    for app_id, resp in (apps or {}).items():
        routes[f"{m.FLATHUB}/appstream/{app_id}"] = resp
    for (kind, name), resp in (pkgs or {}).items():
        api = "formula" if kind == "brew" else "cask"
        routes[f"{m.HOMEBREW_API}/{api}/{name}.json"] = resp
    return routes


def write_brewfile(tmp_path, body):
    path = tmp_path / "test.Brewfile"
    path.write_text(body, encoding="utf-8")
    return path


# --- flatpak verdicts -------------------------------------------------------


def test_flatpak_eol_is_eol_flag_pruned(tmp_path):
    target = write_brewfile(tmp_path, 'flatpak "org.example.Gone"\nflatpak "org.example.Live"\n')
    fetch = FakeFetch(routes_for(
        target,
        eol={"org.example.Gone": "This flatpak is no longer maintained."},
        apps={
            "org.example.Gone": appstream("org.example.Gone", is_eol=True),
            "org.example.Live": appstream("org.example.Live", is_eol=False),
        },
    ))
    removals, deprecated, checked = m.plan(tmp_path, fetch, TODAY)
    assert [(k, n) for k, n, _ in removals[target]] == [("flatpak", "org.example.Gone")]
    assert "no longer maintained" in removals[target][0][2]
    assert deprecated == []
    assert checked == 2


def test_flatpak_delisted_404_pruned(tmp_path):
    target = write_brewfile(tmp_path, 'flatpak "org.example.Gone"\n')
    fetch = FakeFetch(routes_for(target, apps={"org.example.Gone": (404, "")}))
    removals, _, _ = m.plan(tmp_path, fetch, TODAY)
    assert "delisted" in removals[target][0][2]


def test_flatpak_eol_message_only_pruned(tmp_path):
    target = write_brewfile(tmp_path, 'flatpak "org.example.Gone"\n')
    fetch = FakeFetch(routes_for(
        target,
        eol={"org.example.Gone": "Due to changes at Twitter the upstream project has been archived."},
        apps={"org.example.Gone": appstream("org.example.Gone", is_eol=False)},
    ))
    removals, _, _ = m.plan(tmp_path, fetch, TODAY)
    assert "archived" in removals[target][0][2]


def test_flatpak_unexpected_status_aborts(tmp_path):
    write_brewfile(tmp_path, 'flatpak "org.example.Live"\n')
    fetch = FakeFetch(routes_for(tmp_path, apps={"org.example.Live": (503, "")}))
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


def test_flatpak_malformed_appstream_aborts(tmp_path):
    write_brewfile(tmp_path, 'flatpak "org.example.Live"\n')
    fetch = FakeFetch(routes_for(tmp_path, apps={"org.example.Live": (200, "<html>oops</html>")}))
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


def test_eol_message_malformed_aborts(tmp_path):
    write_brewfile(tmp_path, 'flatpak "org.example.Live"\n')
    fetch = FakeFetch({f"{m.FLATHUB}/eol/message": (200, ["not", "a", "map"])})
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


# --- brew/cask verdicts -----------------------------------------------------


def test_brew_disabled_pruned(tmp_path):
    target = write_brewfile(tmp_path, 'brew "gone"\nbrew "live"\n')
    fetch = FakeFetch(routes_for(
        target,
        pkgs={
            ("brew", "gone"): (200, {"name": "gone", "disabled": True, "disable_date": "2026-01-01"}),
            ("brew", "live"): (200, {"name": "live", "disabled": False, "deprecated": False}),
        },
    ))
    removals, deprecated, _ = m.plan(tmp_path, fetch, TODAY)
    assert [(k, n) for k, n, _ in removals[target]] == [("brew", "gone")]
    assert "2026-01-01" in removals[target][0][2]
    assert deprecated == []


def test_cask_disabled_pruned(tmp_path):
    target = write_brewfile(tmp_path, 'cask "gone-cask"\n')
    fetch = FakeFetch(routes_for(
        target,
        pkgs={("cask", "gone-cask"): (200, {"token": "gone-cask", "disabled": True})},
    ))
    removals, _, _ = m.plan(tmp_path, fetch, TODAY)
    assert [(k, n) for k, n, _ in removals[target]] == [("cask", "gone-cask")]


def test_brew_deprecated_reported_not_pruned(tmp_path):
    write_brewfile(tmp_path, 'brew "fading"\n')
    fetch = FakeFetch(routes_for(
        tmp_path,
        pkgs={("brew", "fading"): (200, {"name": "fading", "deprecated": True, "deprecation_date": "2026-06-01"})},
    ))
    removals, deprecated, _ = m.plan(tmp_path, fetch, TODAY)
    assert removals == {}
    assert deprecated == [("brew", "fading", "deprecated upstream since 2026-06-01")]


def test_brew_future_deprecation_ignored(tmp_path):
    write_brewfile(tmp_path, 'brew "fading-later"\n')
    fetch = FakeFetch(routes_for(
        tmp_path,
        pkgs={("brew", "fading-later"): (200, {"name": "fading-later", "deprecated": True, "deprecation_date": "2027-06-01"})},
    ))
    removals, deprecated, _ = m.plan(tmp_path, fetch, TODAY)
    assert removals == {} and deprecated == []


def test_brew_404_kept_aliases_are_installable(tmp_path):
    # formulae.brew.sh 404s installable aliases/keg-only names (nvim, kubectl);
    # existence is validate-brewfiles.sh's job, with a real brew.
    write_brewfile(tmp_path, 'brew "nvim"\n')
    fetch = FakeFetch(routes_for(tmp_path, pkgs={("brew", "nvim"): (404, "")}))
    removals, deprecated, checked = m.plan(tmp_path, fetch, TODAY)
    assert removals == {} and deprecated == [] and checked == 1


def test_tap_qualified_brew_never_fetched(tmp_path):
    write_brewfile(tmp_path, 'brew "someuser/tap/tool", trusted: true\nbrew "live"\n')
    fetch = FakeFetch(routes_for(
        tmp_path,
        pkgs={("brew", "live"): (200, {"name": "live"})},
    ))
    removals, _, checked = m.plan(tmp_path, fetch, TODAY)
    assert removals == {}
    assert checked == 1  # only the unqualified entry was verified
    assert all("someuser" not in url for url in fetch.calls)


def test_brew_unexpected_status_aborts(tmp_path):
    write_brewfile(tmp_path, 'brew "live"\n')
    fetch = FakeFetch(routes_for(tmp_path, pkgs={("brew", "live"): (500, "")}))
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


def test_brew_identity_mismatch_aborts(tmp_path):
    write_brewfile(tmp_path, 'brew "live"\n')
    fetch = FakeFetch(routes_for(tmp_path, pkgs={("brew", "live"): (200, {"name": "other"})}))
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


# --- plan guards and application --------------------------------------------


def test_safety_guard_blocks_mass_removal(tmp_path):
    body = "".join(f'flatpak "org.example.App{i}"\n' for i in range(14))
    write_brewfile(tmp_path, body)
    apps = {f"org.example.App{i}": (404, "") for i in range(12)}
    apps["org.example.App12"] = appstream("org.example.App12")
    apps["org.example.App13"] = appstream("org.example.App13")
    fetch = FakeFetch(routes_for(tmp_path, apps=apps))
    with pytest.raises(m.Abort, match="safety guard"):
        m.plan(tmp_path, fetch, TODAY)


def test_apply_removes_only_matching_lines(tmp_path):
    target = write_brewfile(
        tmp_path,
        '# header\nflatpak "org.example.Gone" # trailing comment\n'
        "flatpak 'org.example.Live'\nbrew \"gone\"  \n",
    )
    fetch = FakeFetch(routes_for(
        target,
        apps={
            "org.example.Gone": appstream("org.example.Gone", is_eol=True),
            "org.example.Live": appstream("org.example.Live"),
        },
        pkgs={
            ("brew", "gone"): (200, {"name": "gone", "disabled": True}),
            ("brew", "absent"): (200, {"name": "absent"}),
        },
    ))
    # 'gone' appears twice in spirit: flatpak Gone + brew gone are distinct keys,
    # and only the planned ones are dropped. Checked = 3 distinct entries.
    removals, _, _ = m.plan(tmp_path, fetch, TODAY)
    m.apply_removals(removals)
    assert target.read_text(encoding="utf-8") == "# header\nflatpak 'org.example.Live'\n"


def test_rewrite_drops_heading_comment_of_removed_entry(tmp_path):
    target = write_brewfile(
        tmp_path,
        "# === APPS ===\n# Group description\n\n"
        '# Gone App - description\nflatpak "org.example.Gone"\n\n'
        '# Live App - description\nflatpak "org.example.Live"\n',
    )
    text = m.rewrite(target, {("flatpak", "org.example.Gone")})
    assert text == (
        "# === APPS ===\n# Group description\n\n"
        '# Live App - description\nflatpak "org.example.Live"\n'
    )


def test_main_dry_run_writes_nothing(tmp_path, capsys):
    target = write_brewfile(tmp_path, 'flatpak "org.example.Gone"\nflatpak "org.example.Live"\n')
    before = target.read_text(encoding="utf-8")
    fetch = FakeFetch(routes_for(
        target,
        apps={
            "org.example.Gone": (404, ""),
            "org.example.Live": appstream("org.example.Live"),
        },
    ))
    assert m.main(["--root", str(tmp_path), "--dry-run"], fetch=fetch, today=TODAY) == 0
    assert target.read_text(encoding="utf-8") == before
    assert "org.example.Gone" in capsys.readouterr().out


def test_main_abort_leaves_files_untouched(tmp_path):
    target = write_brewfile(tmp_path, 'flatpak "org.example.Live"\n')
    before = target.read_text(encoding="utf-8")
    fetch = FakeFetch(routes_for(target, apps={"org.example.Live": (502, "")}))
    assert m.main(["--root", str(tmp_path)], fetch=fetch, today=TODAY) == 1
    assert target.read_text(encoding="utf-8") == before


def test_empty_scan_aborts(tmp_path):
    fetch = FakeFetch(routes_for(tmp_path))
    with pytest.raises(m.Abort):
        m.plan(tmp_path, fetch, TODAY)


def test_report_lists_removals_and_deprecated():
    report = m.render_report(
        {Path("/somewhere/full-desktop.Brewfile"): [("flatpak", "org.example.Gone", "delisted from Flathub (appstream 404)")]},
        [("brew", "fading", "deprecated upstream since 2026-06-01")],
        checked=57,
        fetched_at="2026-12-14 06:41 UTC",
    )
    assert "org.example.Gone" in report
    assert "fading" in report
    assert "57 entries checked, 1 unmaintained" in report
