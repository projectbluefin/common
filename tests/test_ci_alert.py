"""Regression checks for main branch failure alerts."""
import os
import subprocess
from pathlib import Path

import yaml

WORKFLOWS = Path(__file__).resolve().parents[1] / ".github/workflows"


def workflow(name):
    return yaml.safe_load((WORKFLOWS / name).read_text())


def test_e2e_has_one_reporter_and_warns_about_publication():
    watched = workflow("ci-alert.yml")[True]["workflow_run"]["workflows"]
    e2e = workflow("e2e.yml")
    assert e2e["name"] not in watched
    report = e2e["jobs"]["report-failure"]
    assert "github.ref == 'refs/heads/main'" in report["if"]
    assert "already pushed" in report["steps"][0]["run"]


def test_manual_success_can_close_only_main_alerts():
    alert = workflow("ci-alert.yml")
    watched = alert[True]["workflow_run"]["workflows"]
    assert workflow("bazaar-featured-refresh.yml")["name"] in watched
    job = alert["jobs"]["alert"]
    condition = " ".join(job["if"].split())
    assert "github.event.workflow_run.event == 'workflow_dispatch'" in condition
    assert "&& github.event.workflow_run.head_branch == 'main'" in condition
    close = job["steps"][-1]
    assert "conclusion == 'success'" in close["if"]
    script = close["run"].replace("${{ github.repository }}", "example/common")
    check_recovery(script)


def test_e2e_recovery_checks_current_main():
    step = workflow("e2e.yml")["jobs"]["report-failure"]["steps"][0]
    check_recovery(step["run"])


def check_recovery(script):
    mock = """
gh() {
  case "$1 $2" in
    "issue list") echo '[{"number":42,"title":"ci: post-merge E2E is failing on main"}]' ;;
    "api repos/example/common/commits/main") echo current ;;
    "issue view") echo OPEN ;;
    "issue close") echo "closed $3" ;;
    *) return 1 ;;
  esac
}
"""
    for sha, expected in [("older", []), ("current", ["closed 42"])]:
        result = subprocess.run(
            ["bash", "-c", mock + script], check=True, capture_output=True, text=True,
            env=dict(os.environ, REPO="example/common", SHA=sha, RUN_SHA=sha, RUN_URL="run",
                     RESULT="success", EXISTING="42", WORKFLOW="Refresh Bazaar featured apps"),
        )
        assert [line for line in result.stdout.splitlines() if line.startswith("closed ")] == expected
