"""Tests for the shell retry push step in .github/workflows/pr-e2e.yml (#1959)."""

import os
import stat
import subprocess
from pathlib import Path

import yaml

WORKFLOW = Path(__file__).parent.parent / ".github" / "workflows" / "pr-e2e.yml"


def _load_push_step() -> dict:
    data = yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))
    steps = data["jobs"]["compose"]["steps"]
    for step in steps:
        if step.get("name") == "Push composed test image":
            return step
    raise AssertionError("Push composed test image step not found in pr-e2e.yml")


def _make_executable(path: Path, content: str) -> None:
    path.write_text(content, encoding="utf-8")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def _run_push_step(
    tmp_path: Path,
    *,
    fail_push_count: int = 0,
    image_ref: str = "dakota-e2e",
    image_tags: str = "e2e-pr-1959-abc1234",
) -> tuple[subprocess.CompletedProcess[str], Path, Path, Path]:
    step = _load_push_step()
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    log_file = tmp_path / "calls.log"
    stdin_file = tmp_path / "login_stdin.txt"
    auth_path_file = tmp_path / "authfile_path.txt"
    counter_file = tmp_path / "push_count.txt"
    counter_file.write_text("0", encoding="utf-8")

    _make_executable(
        bin_dir / "podman",
        f"""#!/usr/bin/env bash
set -euo pipefail
subcmd="$1"
shift
printf 'podman %s %s\\n' "$subcmd" "$*" >> "{log_file}"
if [[ "$subcmd" == "login" ]]; then
  cat > "{stdin_file}"
  prev=""
  for arg in "$@"; do
    if [[ "$prev" == "--authfile" ]]; then
      printf '%s' "$arg" > "{auth_path_file}"
      printf '{{}}\\n' > "$arg"
    fi
    prev="$arg"
  done
  exit 0
fi
if [[ "$subcmd" == "push" ]]; then
  count="$(cat "{counter_file}")"
  count=$((count + 1))
  printf '%s' "$count" > "{counter_file}"
  if [[ "$count" -le {fail_push_count} ]]; then
    echo 'Error: writing blob: uploading layer chunked: StatusCode: 400, "Bad Request"' >&2
    exit 125
  fi
  exit 0
fi
echo "unexpected podman subcommand: $subcmd" >&2
exit 2
""",
    )

    _make_executable(
        bin_dir / "sleep",
        f"""#!/usr/bin/env bash
printf 'sleep %s\\n' "$*" >> "{log_file}"
""",
    )

    env = os.environ.copy()
    env.update(
        {
            "PATH": f"{bin_dir}:{env['PATH']}",
            "IMAGE_REGISTRY": "ghcr.io/projectbluefin",
            "REGISTRY_USER": "octocat",
            "REGISTRY_PASSWORD": "test-token-value",
            "IMAGE_REF": image_ref,
            "IMAGE_TAGS": image_tags,
        }
    )

    result = subprocess.run(
        ["bash", "-c", step["run"]],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    return result, log_file, stdin_file, auth_path_file


def test_push_step_uses_shell_retry_without_third_party_action():
    step = _load_push_step()
    assert "uses" not in step
    assert step.get("shell") == "bash"
    assert "run" in step
    assert "${{" not in step["run"], "Avoid GitHub expression injection inside run:"
    step_env = step.get("env", {})
    assert set(step_env) >= {
        "REGISTRY_USER",
        "REGISTRY_PASSWORD",
        "IMAGE_REF",
        "IMAGE_TAGS",
    }


def test_push_succeeds_first_attempt(tmp_path: Path):
    result, log_file, stdin_file, auth_path_file = _run_push_step(tmp_path)
    assert result.returncode == 0, result.stderr
    assert stdin_file.read_text(encoding="utf-8") == "test-token-value\n"

    authfile = Path(auth_path_file.read_text(encoding="utf-8"))
    assert not authfile.exists(), "Temporary authfile must be cleaned up on exit"
    assert not authfile.parent.exists(), "Temporary auth dir must be cleaned up on exit"

    calls = log_file.read_text(encoding="utf-8").splitlines()
    assert len(calls) == 2
    assert calls[0] == (
        f"podman login --authfile {authfile} ghcr.io -u octocat --password-stdin"
    )
    assert calls[1] == (
        f"podman push --authfile {authfile} --compression-format=zstd:chunked "
        "--tls-verify=true "
        "localhost/dakota-e2e:e2e-pr-1959-abc1234 "
        "docker://ghcr.io/projectbluefin/dakota-e2e:e2e-pr-1959-abc1234"
    )


def test_push_retries_after_transient_failures_and_succeeds(tmp_path: Path):
    result, log_file, _, auth_path_file = _run_push_step(tmp_path, fail_push_count=2)
    assert result.returncode == 0, result.stderr

    calls = log_file.read_text(encoding="utf-8").splitlines()
    push_calls = [c for c in calls if c.startswith("podman push ")]
    sleep_calls = [c for c in calls if c.startswith("sleep ")]
    assert len(push_calls) == 3
    assert sleep_calls == ["sleep 15", "sleep 30"]

    authfile = Path(auth_path_file.read_text(encoding="utf-8"))
    assert not authfile.parent.exists()


def test_push_fails_after_three_failed_attempts(tmp_path: Path):
    result, log_file, _, auth_path_file = _run_push_step(tmp_path, fail_push_count=3)
    assert result.returncode != 0
    assert "push of e2e-pr-1959-abc1234 failed after 3 attempts" in result.stderr

    calls = log_file.read_text(encoding="utf-8").splitlines()
    push_calls = [c for c in calls if c.startswith("podman push ")]
    sleep_calls = [c for c in calls if c.startswith("sleep ")]
    assert len(push_calls) == 3
    assert sleep_calls == ["sleep 15", "sleep 30"]

    authfile = Path(auth_path_file.read_text(encoding="utf-8"))
    assert not authfile.parent.exists()


def test_push_fails_when_tags_empty(tmp_path: Path):
    result, log_file, _, auth_path_file = _run_push_step(tmp_path, image_tags="")
    assert result.returncode != 0
    assert "no image tags to push" in result.stderr
    calls = log_file.read_text(encoding="utf-8").splitlines()
    assert not any(c.startswith("podman push ") for c in calls)
    authfile = Path(auth_path_file.read_text(encoding="utf-8"))
    assert not authfile.parent.exists()


def test_push_handles_multiple_newline_tags_and_qualified_ref(tmp_path: Path):
    result, log_file, _, auth_path_file = _run_push_step(
        tmp_path,
        image_ref="localhost/dakota-e2e",
        image_tags="tag-one\ntag-two",
    )
    assert result.returncode == 0, result.stderr

    authfile = Path(auth_path_file.read_text(encoding="utf-8"))
    calls = log_file.read_text(encoding="utf-8").splitlines()
    push_calls = [c for c in calls if c.startswith("podman push ")]
    assert push_calls == [
        f"podman push --authfile {authfile} --compression-format=zstd:chunked "
        "--tls-verify=true "
        "localhost/dakota-e2e:tag-one "
        "docker://ghcr.io/projectbluefin/dakota-e2e:tag-one",
        f"podman push --authfile {authfile} --compression-format=zstd:chunked "
        "--tls-verify=true "
        "localhost/dakota-e2e:tag-two "
        "docker://ghcr.io/projectbluefin/dakota-e2e:tag-two",
    ]
