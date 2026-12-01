"""Regression checks for the composed Common E2E workflow."""

from pathlib import Path

import yaml


ROOT = Path(__file__).parent.parent
PR_E2E_WORKFLOW = ROOT / ".github/workflows/pr-e2e.yml"


def test_pr_e2e_image_name_identifies_dakota_common():
    workflow = yaml.safe_load(PR_E2E_WORKFLOW.read_text(encoding="utf-8"))
    image_name = workflow["env"]["IMAGE_NAME"]

    assert "dakota" in image_name
    assert image_name.endswith("-common")

