"""The composed PR E2E image name selects the testsuite scenario set (#1750)."""
import re
from pathlib import Path

WORKFLOW = Path(__file__).parent.parent / ".github" / "workflows" / "pr-e2e.yml"


def _image_name():
    m = re.search(r"^\s+IMAGE_NAME:\s*(\S+)\s*$", WORKFLOW.read_text(), re.M)
    assert m, "IMAGE_NAME not found in pr-e2e.yml"
    return m.group(1)


def test_image_name_is_dakota():
    assert "dakota" in _image_name()


def test_image_name_is_recognised_as_composed_common():
    # Mirrors testsuite v1 is_composed_common_image(): "common", "dakota-e2e"
    # or a "-common" suffix.
    name = _image_name()
    assert name in ("common", "dakota-e2e") or name.endswith("-common")
