"""Tests for system_files/bluefin/etc/bazaar/hooks.py

Hooks are invoked by Bazaar with environment variables set. Each hook
returns a response string on stdout. We test the state machine logic by
setting the relevant env vars and capturing the printed response.
"""

import importlib.util
import io
import os
import re
import sys
from pathlib import Path
from unittest.mock import MagicMock, patch

import pytest
import yaml

HOOKS_PATH = (
    Path(__file__).parent.parent
    / "system_files/bluefin/etc/bazaar/hooks.py"
)
BAZAAR_YAML = HOOKS_PATH.with_name("bazaar.yaml")


def _load_hooks(env: dict) -> str:
    """Execute hooks.py under a given environment, return stdout."""
    resp, _ = _load_hooks_with_mock(env)
    return resp


def _load_hooks_with_mock(env: dict) -> tuple[str, list]:
    """Execute hooks.py under a given environment, return stdout and Popen calls."""
    env_defaults = {
        "BAZAAR_HOOK_INITIATED_UNIX_STAMP": "0",
        "BAZAAR_HOOK_INITIATED_UNIX_STAMP_USEC": "0",
        "BAZAAR_HOOK_ID": "",
        "BAZAAR_HOOK_TYPE": "",
        "BAZAAR_HOOK_WAS_ABORTED": "",
        "BAZAAR_HOOK_DIALOG_ID": "",
        "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "",
        "BAZAAR_APPID": "",
        "BAZAAR_TS_APPID": "",
        "BAZAAR_TS_TYPE": "",
        "BAZAAR_HOOK_STAGE": "",
        "BAZAAR_HOOK_STAGE_IDX": "",
    }
    env_defaults.update(env)

    buf = io.StringIO()
    popen_calls = []

    with patch.dict(os.environ, env_defaults, clear=True):
        with patch("subprocess.Popen") as mock_popen:
            mock_popen.return_value = MagicMock()
            mock_popen.side_effect = lambda args, **kwargs: (popen_calls.append(args), MagicMock())[1]
            spec = importlib.util.spec_from_file_location("hooks", HOOKS_PATH)
            mod = importlib.util.module_from_spec(spec)
            old_stdout = sys.stdout
            sys.stdout = buf
            try:
                spec.loader.exec_module(mod)
            except SystemExit:
                pass
            finally:
                sys.stdout = old_stdout

    return buf.getvalue().strip(), popen_calls


# ---------------------------------------------------------------------------
# JetBrains hook
# ---------------------------------------------------------------------------

class TestJetbrainsHook:
    def test_setup_install_jetbrains_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "com.jetbrains.IntelliJIdea",
        })
        assert resp == "ok"

    def test_setup_install_pycharm_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "com.jetbrains.PyCharm-Community",
        })
        assert resp == "ok"

    def test_setup_install_android_studio_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "com.google.AndroidStudio",
        })
        assert resp == "ok"

    def test_setup_non_jetbrains_returns_pass(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "org.gnome.Calculator",
        })
        assert resp == "pass"

    def test_setup_update_returns_pass(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "update",
            "BAZAAR_TS_APPID": "com.jetbrains.IntelliJIdea",
        })
        assert resp == "pass"

    @pytest.mark.parametrize("appid,dialog,expected", [
        ("com.jetbrains.IntelliJ-IDEA-Community", "jetbrains-warning", "ok"),
        ("com.jetbrains.IntelliJ-IDEA-Community", "android-studio-warning", "pass"),
        ("com.google.AndroidStudio", "android-studio-warning", "ok"),
        ("com.google.AndroidStudio", "jetbrains-warning", "pass"),
    ])
    def test_setup_dialog_shows_only_dialog_naming_the_app(self, appid, dialog, expected):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "setup-dialog",
            "BAZAAR_HOOK_DIALOG_ID": dialog,
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == expected

    def test_every_app_gets_a_dialog_defined_in_bazaar_yaml(self):
        # If setup-dialog passes on every dialog, Bazaar proceeds straight to
        # the action stage without asking, so each app must match one dialog.
        config = yaml.safe_load(BAZAAR_YAML.read_text())
        hook = next(h for h in config["hooks"] if h["id"] == "jetbrains-toolbox")
        for appid in ("com.jetbrains.PyCharm-Community", "com.google.AndroidStudio"):
            shown = [
                d["id"] for d in hook["dialogs"]
                if _load_hooks({
                    "BAZAAR_HOOK_ID": "jetbrains-toolbox",
                    "BAZAAR_HOOK_STAGE": "setup-dialog",
                    "BAZAAR_HOOK_DIALOG_ID": d["id"],
                    "BAZAAR_TS_TYPE": "install",
                    "BAZAAR_TS_APPID": appid,
                }) == "ok"
            ]
            assert len(shown) == 1, (appid, shown)

    def test_teardown_dialog_run_devmode_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "teardown-dialog",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "run-devmode",
        })
        assert resp == "ok"

    def test_teardown_dialog_other_returns_abort(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "teardown-dialog",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "cancel",
        })
        assert resp == "abort"

    def test_catch_returns_abort(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "catch",
        })
        assert resp == "abort"

    def test_teardown_returns_deny(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "teardown",
        })
        assert resp == "deny"

    def test_action_spawns_chairlift_dx_mode(self):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": "jetbrains-toolbox",
            "BAZAAR_HOOK_STAGE": "action",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "run-devmode",
        })
        assert resp == ""
        assert len(calls) == 1
        assert calls[0] == [
            "flatpak-spawn", "--host",
            "/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper",
            "--dx-mode",
        ]

# ---------------------------------------------------------------------------
# Brew-installed IDE hooks (VSCode, VSCodium, Zed, Cursor, Antigravity)
# ---------------------------------------------------------------------------

IDE_CASES = [
    ("vscode", "com.visualstudio.code", "com.vscodium.codium", "ublue-os/tap/visual-studio-code-linux"),
    ("vscodium", "com.vscodium.codium", "com.visualstudio.code", "ublue-os/tap/vscodium-linux"),
    ("zed", "dev.zed.Zed", "org.mozilla.firefox", "zed"),
    ("cursor", "co.anysphere.cursor", "com.google.AntigravityIDE", "ublue-os/experimental-tap/cursor-linux"),
    ("antigravity", "com.google.AntigravityIDE", "co.anysphere.cursor", "ublue-os/tap/antigravity-ide-linux"),
]


@pytest.mark.parametrize("hook_id,appid,other_appid,brew_pkg", IDE_CASES)
class TestIDEHook:
    def test_setup_install_returns_ok(self, hook_id, appid, other_appid, brew_pkg):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": hook_id,
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == "ok"

    @pytest.mark.parametrize("transaction_type", ["update", "uninstall"])
    def test_setup_non_install_returns_pass(self, hook_id, appid, other_appid, brew_pkg, transaction_type):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": hook_id,
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": transaction_type,
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == "pass"
        assert calls == []

    def test_config_wires_dialog_and_handler(self, hook_id, appid, other_appid, brew_pkg):
        config = yaml.safe_load(HOOKS_PATH.with_name("bazaar.yaml").read_text())
        hooks = [hook for hook in config["hooks"] if hook["id"] == hook_id]
        assert len(hooks) == 1
        hook = hooks[0]
        assert hook["when"] == "before-transaction"
        assert re.search(hook["check-appid-regex"], appid)
        assert not re.search(hook["check-appid-regex"], other_appid)
        assert hook["shell"] == "exec python3 /run/host/etc/bazaar/hooks.py"
        dialog, = hook["dialogs"]
        assert dialog["default-response-id"] == "cancel"
        assert {option["id"] for option in dialog["options"]} == {"cancel", "download", "run-devmode"}

    def test_setup_other_app_returns_pass(self, hook_id, appid, other_appid, brew_pkg):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": hook_id,
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": other_appid,
        })
        assert resp == "pass"

    @pytest.mark.parametrize("stage,dialog_response,expected", [
        ("setup-dialog", None, "ok"),
        ("teardown-dialog", "download", "ok"),
        ("teardown-dialog", "run-devmode", "ok"),
        ("teardown-dialog", "cancel", "abort"),
        ("catch", None, "abort"),
        ("teardown", None, "deny"),
    ])
    def test_stage_response(self, hook_id, appid, other_appid, brew_pkg, stage, dialog_response, expected):
        env = {"BAZAAR_HOOK_ID": hook_id, "BAZAAR_HOOK_STAGE": stage}
        if dialog_response:
            env["BAZAAR_HOOK_DIALOG_RESPONSE_ID"] = dialog_response
        assert _load_hooks(env) == expected

    def test_action_download_spawns_brew(self, hook_id, appid, other_appid, brew_pkg):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": hook_id,
            "BAZAAR_HOOK_STAGE": "action",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "download",
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == ""
        assert len(calls) == 1
        cmd = " ".join(calls[0])
        tap = brew_pkg.rsplit("/", 1)[0] if "/" in brew_pkg else "ublue-os/tap"
        assert f"brew tap {tap};" in cmd
        assert f"brew trust {tap};" in cmd
        assert f"brew install --cask {brew_pkg}" in cmd

    def test_action_run_devmode_spawns_chairlift_dx_mode(self, hook_id, appid, other_appid, brew_pkg):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": hook_id,
            "BAZAAR_HOOK_STAGE": "action",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "run-devmode",
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == ""
        assert len(calls) == 1
        assert calls[0] == [
            "flatpak-spawn", "--host",
            "/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper",
            "--dx-mode",
        ]



# ---------------------------------------------------------------------------
# Steam hook
# ---------------------------------------------------------------------------

class TestSteamHook:
    def test_setup_install_steam_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "com.valvesoftware.Steam",
        })
        assert resp == "ok"

    def test_setup_install_non_steam_returns_pass(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "install",
            "BAZAAR_TS_APPID": "com.valvesoftware.SteamLink",
        })
        assert resp == "pass"

    def test_setup_update_returns_pass(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": "update",
            "BAZAAR_TS_APPID": "com.valvesoftware.Steam",
        })
        assert resp == "pass"

    def test_setup_dialog_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "setup-dialog",
        })
        assert resp == "ok"

    def test_teardown_dialog_open_chairlift_returns_ok(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "teardown-dialog",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "open-chairlift",
        })
        assert resp == "ok"

    def test_teardown_dialog_cancel_returns_abort(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "teardown-dialog",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "cancel",
        })
        assert resp == "abort"

    def test_catch_returns_abort(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "catch",
        })
        assert resp == "abort"

    def test_teardown_returns_deny(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "teardown",
        })
        assert resp == "deny"

    def test_action_spawns_chairlift(self):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": "steam",
            "BAZAAR_HOOK_STAGE": "action",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "open-chairlift",
            "BAZAAR_TS_APPID": "com.valvesoftware.Steam",
        })
        assert resp == ""
        assert len(calls) == 1
        assert calls[0] == [
            "flatpak-spawn", "--host",
            "/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper",
        ]

# ---------------------------------------------------------------------------
# FlatPark redirect hooks (MEGAsync)
# ---------------------------------------------------------------------------

class TestMegasyncHook:
    def test_config_matches_only_megasync(self):
        config = yaml.safe_load(BAZAAR_YAML.read_text())
        hook, = [h for h in config["hooks"] if h["id"] == "megasync"]
        assert hook["when"] == "before-transaction"
        assert re.search(hook["check-appid-regex"], "nz.mega.MEGAsync")
        assert not re.search(hook["check-appid-regex"], "nz.mega.MEGAsyncX")
        assert hook["shell"] == "exec python3 /run/host/etc/bazaar/hooks.py"
        dialog, = hook["dialogs"]
        assert dialog["default-response-id"] == "cancel"

    @pytest.mark.parametrize("transaction_type,appid,expected", [
        ("install", "nz.mega.MEGAsync", "ok"),
        ("update", "nz.mega.MEGAsync", "pass"),
        ("uninstall", "nz.mega.MEGAsync", "pass"),
        ("install", "org.gnome.Calculator", "pass"),
    ])
    def test_setup_intercepts_only_megasync_install(self, transaction_type, appid, expected):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": "megasync",
            "BAZAAR_HOOK_STAGE": "setup",
            "BAZAAR_TS_TYPE": transaction_type,
            "BAZAAR_TS_APPID": appid,
        })
        assert resp == expected
        assert calls == []

    @pytest.mark.parametrize("stage,dialog_response,expected", [
        ("setup-dialog", None, "ok"),
        ("teardown-dialog", "install-flatpark", "ok"),
        ("teardown-dialog", "cancel", "abort"),
        ("catch", None, "abort"),
        ("teardown", None, "deny"),
    ])
    def test_stage_response(self, stage, dialog_response, expected):
        env = {"BAZAAR_HOOK_ID": "megasync", "BAZAAR_HOOK_STAGE": stage}
        if dialog_response:
            env["BAZAAR_HOOK_DIALOG_RESPONSE_ID"] = dialog_response
        assert _load_hooks(env) == expected

    def test_action_installs_from_flatpark_remote(self):
        resp, calls = _load_hooks_with_mock({
            "BAZAAR_HOOK_ID": "megasync",
            "BAZAAR_HOOK_STAGE": "action",
            "BAZAAR_HOOK_DIALOG_RESPONSE_ID": "install-flatpark",
            "BAZAAR_TS_APPID": "nz.mega.MEGAsync",
        })
        assert resp == ""
        assert len(calls) == 1
        assert calls[0][:2] == ["flatpak-spawn", "--host"]
        assert "flatpak install --system flatpark nz.mega.MEGAsync;" in calls[0][-1]

# ---------------------------------------------------------------------------
# Unknown hook ID
# ---------------------------------------------------------------------------

class TestUnknownHook:
    def test_unknown_hook_returns_pass(self):
        resp = _load_hooks({
            "BAZAAR_HOOK_ID": "unknown-hook-xyz",
            "BAZAAR_HOOK_STAGE": "setup",
        })
        assert resp == "pass"
