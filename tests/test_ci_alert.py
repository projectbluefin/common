"""Regression checks for main branch failure alerts."""
import os
import subprocess
from pathlib import Path

import pytest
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


def report_runs(result, run_cancelled, ref="refs/heads/main"):
    """Evaluate the E2E alert job's `if` for one outcome of the e2e job."""
    condition = " ".join(workflow("e2e.yml")["jobs"]["report-failure"]["if"].split())
    for old, new in [
        ("always()", "True"),
        ("!cancelled()", str(not run_cancelled)),
        ("needs.e2e.result", repr(result)),
        ("github.ref", repr(ref)),
        ("&&", "and"),
        ("||", "or"),
    ]:
        condition = condition.replace(old, new)
    return eval(condition, {"__builtins__": {}})


# A job that hits its time limit ends as `cancelled`, and so does its run.
@pytest.mark.parametrize("run_cancelled", [True, False])
def test_e2e_reports_cancelled_or_timed_out_runs_on_main(run_cancelled):
    assert report_runs("cancelled", run_cancelled)
    assert not report_runs("cancelled", run_cancelled, ref="refs/heads/topic")


@pytest.mark.parametrize(
    "issues, expected",
    [
        ("[]", "issue create"),
        ('[{"number":42,"title":"ci: post-merge E2E is failing on main","author":{"login":"app/github-actions"}}]', "issue comment"),
        ('[{"number":9,"title":"ci: post-merge E2E is failing on main","author":{"login":"stranger"}}]', "issue create"),
    ],
)
def test_e2e_cancelled_run_opens_or_updates_one_alert(issues, expected):
    step = workflow("e2e.yml")["jobs"]["report-failure"]["steps"][0]
    mock = """
gh() {
  case "$1 $2" in
    "issue list") echo "$ISSUES" ;;
    "issue create"|"issue comment"|"issue close") echo "called $1 $2" ;;
    *) return 1 ;;
  esac
}
"""
    result = subprocess.run(
        ["bash", "-c", mock + step["run"]], check=True, capture_output=True, text=True,
        env=dict(os.environ, REPO="example/common", SHA="current", RUN_URL="run",
                 RESULT="cancelled", ISSUES=issues),
    )
    calls = [line for line in result.stdout.splitlines() if line.startswith("called ")]
    assert calls == [f"called {expected}"]


def check_recovery(script):
    mock = """
gh() {
  case "$1 $2" in
    "issue list") echo '[{"number":42,"title":"ci: post-merge E2E is failing on main","author":{"login":"app/github-actions"}}]' ;;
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
