"""Coverage for the shipped on-device agent bundle.

`scripts/generate_skill_index.py` copies every `scope: on-device` skill into
`system_files/shared/usr/share/ublue-os/agent/`, which ships inside every
image. That bundle IS an artifact, so its generation, drift detection, and
self-healing cleanup are tested here. Doc formatting is deliberately not a
gate (see docs/skills/ci-tooling/SKILL.md) — nothing else tests these paths.
"""
from __future__ import annotations

import importlib.util
import json
import re
import sys
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
GENERATE_SKILL_INDEX = REPO_ROOT / "scripts/generate_skill_index.py"
REPO_MAP_SOURCE_RE = re.compile(r"^\|\s*`([^`]+)`\s*\|\s*`(docs/skills/[^`<*]+)`\s*\|$", re.M)


def load_generate_skill_index():
    spec = importlib.util.spec_from_file_location(
        "generate_skill_index", GENERATE_SKILL_INDEX
    )
    mod = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(mod)
    return mod


def redirect_to(mod, repo_root: Path) -> None:
    """Point the module at a throwaway tree. Every path derives from these two
    names, so nothing else needs patching."""
    mod.REPO_ROOT = repo_root
    mod.SKILLS_DIR = repo_root / "docs" / "skills"


def write_skill(
    path: Path,
    *,
    scope: str | None,
    skill_id: str | None = None,
    body: str = "Body\n",
) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    sid = skill_id or (path.parent.name if path.name == "SKILL.md" else path.stem)
    entry = f"docs/skills/{sid}/SKILL.md" if path.name == "SKILL.md" else f"docs/skills/{path.name}"
    lines = [
        f"id: {sid}",
        f"name: {sid}",
        f'one_line_purpose: "{sid} purpose"',
        f"entry_point: {entry}",
        "category: reference",
        "status: active",
        "tags: [docs]",
        f'description: "{sid} description"',
        'version: "1.0"',
        'last_updated: "2026-08-01"',
    ]
    if scope:
        lines.append(f"scope: {scope}")
    lines += ["metadata:", "  type: reference"]
    path.write_text("---\n" + "\n".join(lines) + "\n---\n\n" + body)


def bundle_dir(repo_root: Path) -> Path:
    return repo_root / "system_files/shared/usr/share/ublue-os/agent"


def on_device_tree(tmp_path: Path) -> Path:
    """alpha + beta ship on-device; gamma does not."""
    skills = tmp_path / "docs" / "skills"
    write_skill(skills / "alpha.md", scope="on-device")
    write_skill(skills / "beta.md", scope="on-device")
    write_skill(skills / "gamma.md", scope=None)
    return tmp_path


def run(mod, monkeypatch: pytest.MonkeyPatch, flag: str) -> int:
    monkeypatch.setattr(sys, "argv", ["generate_skill_index.py", flag])
    return mod.main()


def test_write_bundle_ships_only_on_device_skills(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)

    assert run(mod, monkeypatch, "--write") == 0

    index = json.loads((bundle_dir(repo_root) / "index.json").read_text())
    assert [s["id"] for s in index["skills"]] == ["alpha", "beta"]
    assert index["skills"][0]["entry_point"] == "skills/alpha.md"

    bundle = bundle_dir(repo_root)
    assert (bundle / "skills/alpha.md").exists()
    assert (bundle / "skills/beta.md").exists()
    assert not (bundle / "skills/gamma.md").exists()

    # The banner must land below the YAML front matter, or the shipped copy
    # stops parsing as a skill on the device.
    text = (bundle / "skills/alpha.md").read_text()
    assert "ON-DEVICE EDITION" in text
    assert text.index("---\n") < text.index("ON-DEVICE EDITION")
    assert mod.FRONTMATTER_RE.match(text) is not None

    # A fresh --write is check-clean.
    assert run(mod, monkeypatch, "--check") == 0


def test_check_fails_when_on_device_skill_not_shipped(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)
    assert run(mod, monkeypatch, "--write") == 0

    (bundle_dir(repo_root) / "skills/beta.md").unlink()

    assert run(mod, monkeypatch, "--check") == 1
    assert "is stale" in capsys.readouterr().err


def test_check_fails_on_source_edit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)
    assert run(mod, monkeypatch, "--write") == 0

    alpha = repo_root / "docs" / "skills" / "alpha.md"
    alpha.write_text(alpha.read_text().replace("Body", "Edited"))

    assert run(mod, monkeypatch, "--check") == 1
    assert "is stale" in capsys.readouterr().err


def test_write_bundle_removes_stale_copy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A skill that loses `scope: on-device` must not leave an orphaned copy
    # behind that --check would then refuse to clear.
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)
    assert run(mod, monkeypatch, "--write") == 0
    assert (bundle_dir(repo_root) / "skills/beta.md").exists()

    beta = repo_root / "docs" / "skills" / "beta.md"
    beta.write_text(beta.read_text().replace("scope: on-device\n", ""))

    assert run(mod, monkeypatch, "--write") == 0
    assert not (bundle_dir(repo_root) / "skills/beta.md").exists()
    assert run(mod, monkeypatch, "--check") == 0


def test_malformed_on_device_skill_exits_cleanly(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    # A missing required key must be a one-line error, not a traceback in CI.
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)

    alpha = repo_root / "docs" / "skills" / "alpha.md"
    alpha.write_text(
        alpha.read_text().replace('one_line_purpose: "alpha purpose"\n', "")
    )

    assert run(mod, monkeypatch, "--check") == 1
    assert "missing front-matter key" in capsys.readouterr().err


def test_committed_bundle_is_current() -> None:
    # The real checkout must ship a bundle that matches its sources.
    mod = load_generate_skill_index()
    assert mod.check_bundle() == []


@pytest.mark.parametrize("notes", [
    "# Notes\n\nscope: on-device\n",
    "---\n- a\n- b\n---\n",
    "---\ndescription: [unfinished\n---\n\nscope: on-device\n",
])
def test_unscoped_notes_cannot_block_or_change_bundle(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, notes: str
) -> None:
    mod = load_generate_skill_index()
    redirect_to(mod, on_device_tree(tmp_path))
    assert run(mod, monkeypatch, "--write") == 0
    bundle = bundle_dir(tmp_path)
    before = {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()}
    (tmp_path / "docs/skills/notes.md").write_text(notes)

    assert run(mod, monkeypatch, "--check") == 0
    assert run(mod, monkeypatch, "--write") == 0
    assert {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()} == before


@pytest.mark.parametrize("damage", ["invalid-yaml", "missing-delimiter"])
def test_broken_declared_skill_cannot_be_silently_removed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, damage: str
) -> None:
    mod = load_generate_skill_index()
    redirect_to(mod, on_device_tree(tmp_path))
    assert run(mod, monkeypatch, "--write") == 0
    bundle = bundle_dir(tmp_path)
    before = {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()}
    alpha = tmp_path / "docs/skills/alpha.md"
    if damage == "invalid-yaml":
        alpha.write_text(alpha.read_text().replace('description: "alpha description"', 'description: [unfinished'))
    else:
        alpha.write_text(alpha.read_text().replace("\n---\n", "\n", 1))

    assert run(mod, monkeypatch, "--check") == 1
    assert run(mod, monkeypatch, "--write") == 1
    assert {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()} == before


def test_committed_bundle_has_no_broken_local_links() -> None:
    """Every local Markdown link across system_files/shared/usr/share/ublue-os/agent/**/*.md
    must resolve to an existing file inside the shipped bundle (absolute GitHub
    links are allowed), no reference subdirectories may ship in skills/, and
    every source path in repo-map.md must exist in the repository."""
    mod = load_generate_skill_index()
    bundle = bundle_dir(REPO_ROOT)
    md_files = sorted(bundle.rglob("*.md"))
    assert md_files, "expected Markdown files in the shipped agent bundle"

    assert mod.check_bundle_links() == []

    # Only top-level skills/<id>.md files ship — repo-only references stay on GitHub.
    shipped_skills = sorted(
        p.relative_to(bundle / "skills").as_posix()
        for p in (bundle / "skills").rglob("*")
        if p.is_file()
    )
    index = json.loads((bundle / "index.json").read_text())
    expected_skills = sorted(
        s["entry_point"].removeprefix("skills/") for s in index["skills"]
    )
    assert shipped_skills == expected_skills

    # Verify repo-map.md source paths exist in the repository so deleted skills
    # (such as devmode.md) cannot leave dangling entries behind.
    repo_map = (bundle / "repo-map.md").read_text()
    mapped = REPO_MAP_SOURCE_RE.findall(repo_map)
    assert mapped, "expected on-device skill rows in agent/repo-map.md"
    missing_sources = [
        (skill_id, src) for skill_id, src in mapped if not (REPO_ROOT / src).is_file()
    ]
    assert missing_sources == []


def test_directory_skill_rewrites_reference_and_repo_links_to_github(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    skills = tmp_path / "docs" / "skills"
    (tmp_path / "ACTIONS-SECURITY.md").write_text("# Security\n")
    write_skill(skills / "beta.md", scope="on-device")
    write_skill(skills / "repo-only.md", scope=None)
    write_skill(
        skills / "alpha" / "SKILL.md",
        scope="on-device",
        body=(
            "See [details](references/details.md) and "
            "[section](references/details.md#sec).\n"
            "Shipped peer: [beta](../beta.md).\n"
            "Repo docs: [repo-only](../repo-only.md) and "
            "[`ACTIONS-SECURITY.md`](../../../ACTIONS-SECURITY.md).\n"
            "Ignore inline `[not-a-link](missing.md)`.\n"
            "```markdown\n"
            "[fenced-link](also-missing.md)\n"
            "```\n"
        ),
    )
    refs = skills / "alpha" / "references"
    refs.mkdir(parents=True)
    (refs / "details.md").write_text("Developer reference page.\n")

    mod = load_generate_skill_index()
    redirect_to(mod, tmp_path)

    assert run(mod, monkeypatch, "--write") == 0
    assert run(mod, monkeypatch, "--check") == 0

    bundle = bundle_dir(tmp_path)
    assert not (bundle / "skills/alpha").exists()
    alpha_text = (bundle / "skills/alpha.md").read_text()
    assert (
        "[details](https://github.com/projectbluefin/common/blob/main/docs/skills/alpha/references/details.md)"
        in alpha_text
    )
    assert (
        "[section](https://github.com/projectbluefin/common/blob/main/docs/skills/alpha/references/details.md#sec)"
        in alpha_text
    )
    assert "[beta](beta.md)" in alpha_text
    assert (
        "[repo-only](https://github.com/projectbluefin/common/blob/main/docs/skills/repo-only.md)"
        in alpha_text
    )
    assert (
        "[`ACTIONS-SECURITY.md`](https://github.com/projectbluefin/common/blob/main/ACTIONS-SECURITY.md)"
        in alpha_text
    )
    assert "`[not-a-link](missing.md)`" in alpha_text
    assert "[fenced-link](also-missing.md)" in alpha_text
    assert mod.check_bundle_links() == []


def test_write_bundle_removes_stale_nested_files_and_empty_dirs(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    skills = tmp_path / "docs" / "skills"
    write_skill(
        skills / "alpha" / "SKILL.md",
        scope="on-device",
        body="See [a](references/a.md).\n",
    )
    refs = skills / "alpha" / "references"
    refs.mkdir(parents=True)
    (refs / "a.md").write_text("Developer reference.\n")

    mod = load_generate_skill_index()
    redirect_to(mod, tmp_path)
    assert run(mod, monkeypatch, "--write") == 0

    bundle = bundle_dir(tmp_path)
    stale = bundle / "skills/alpha/references/a.md"
    stale.parent.mkdir(parents=True)
    stale.write_text("Stale shipped copy.\n")

    # Stray nested files under skills/ are caught by --check and cleaned by --write.
    assert run(mod, monkeypatch, "--check") == 1
    assert run(mod, monkeypatch, "--write") == 0
    assert not (bundle / "skills/alpha").exists()
    assert (bundle / "skills/alpha.md").exists()
    assert run(mod, monkeypatch, "--check") == 0


def test_unshipped_reference_edit_does_not_drift_but_deletion_fails_check(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    skills = tmp_path / "docs" / "skills"
    write_skill(
        skills / "alpha" / "SKILL.md",
        scope="on-device",
        body="See [a](references/a.md).\n",
    )
    refs = skills / "alpha" / "references"
    refs.mkdir(parents=True)
    (refs / "a.md").write_text("Original.\n")

    mod = load_generate_skill_index()
    redirect_to(mod, tmp_path)
    assert run(mod, monkeypatch, "--write") == 0

    # Editing an unshipped reference doc does not cause bundle drift.
    (refs / "a.md").write_text("Edited.\n")
    assert run(mod, monkeypatch, "--check") == 0

    # Deleting a linked reference doc still fails as a broken relative link.
    (refs / "a.md").unlink()
    assert run(mod, monkeypatch, "--check") == 1
    assert "broken relative link" in capsys.readouterr().err


def test_check_fails_on_broken_local_link_in_bundle_doc(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)
    assert run(mod, monkeypatch, "--write") == 0

    (repo_root / "README.md").write_text("# Root\n")
    bundle = bundle_dir(repo_root)
    (bundle / "SKILL.md").write_text(
        "| Valid | [alpha](skills/alpha.md) |\n"
        "| GitHub | [docs](https://github.com/projectbluefin/common/blob/main/docs/skills/alpha.md) |\n"
        "| Broken | [missing](skills/devmode.md) |\n"
        "| Escape | [root](../../../../../README.md) |\n"
    )

    assert run(mod, monkeypatch, "--check") == 1
    err = capsys.readouterr().err
    assert "skills/alpha.md" not in err
    assert "https://github.com/projectbluefin/common/blob/main/" not in err
    assert "skills/devmode.md" in err
    assert "../../../../../README.md" in err


def test_broken_source_link_fails_cleanly_without_corrupting_bundle(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys
) -> None:
    repo_root = on_device_tree(tmp_path)
    mod = load_generate_skill_index()
    redirect_to(mod, repo_root)
    assert run(mod, monkeypatch, "--write") == 0
    bundle = bundle_dir(repo_root)
    before = {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()}

    alpha = repo_root / "docs" / "skills" / "alpha.md"
    alpha.write_text(alpha.read_text() + "See [nope](references/nope.md).\n")

    assert run(mod, monkeypatch, "--check") == 1
    assert "broken relative link" in capsys.readouterr().err
    assert run(mod, monkeypatch, "--write") == 1
    assert "broken relative link" in capsys.readouterr().err
    assert {p.relative_to(bundle): p.read_bytes() for p in bundle.rglob("*") if p.is_file()} == before
