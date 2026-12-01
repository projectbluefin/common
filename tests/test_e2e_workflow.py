"""Regression checks for the composed Common E2E workflow."""

from pathlib import Path

import yaml


ROOT = Path(__file__).parent.parent
PR_E2E_WORKFLOW = ROOT / ".github/workflows/pr-e2e.yml"
TESTSUITE_WORKFLOW = ROOT / ".github/workflows/run-testsuite.yml"


def test_pr_e2e_image_name_identifies_dakota_common():
    workflow = yaml.safe_load(PR_E2E_WORKFLOW.read_text(encoding="utf-8"))
    image_name = workflow["env"]["IMAGE_NAME"]

    assert "dakota" in image_name
    assert image_name.endswith("-common")


def test_testsuite_pin_handles_dakota_common_image_classification():
    workflow = TESTSUITE_WORKFLOW.read_text(encoding="utf-8")

    assert (
        "projectbluefin/testsuite/.github/workflows/e2e.yml"
        "@fd4ce51a69f1bb7634ee2aaa097d5752bf67b18a"
    ) in workflow
