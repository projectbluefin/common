# OEM Hardware Hooks — Hook Patterns and Migration Guide

Part of [oem-hardware-hooks](../SKILL.md) — version-script safe/anti-patterns; migrating a hook from downstream to common; retiring obsolete hardware workarounds; colormgr subcommands.

---

## The version-script contract — safe and anti-patterns

### Canonical safe pattern (from `11-asus.sh` and `20-oem-brew.sh`)

`version-script-check` is a **gate that records no version** — it tells you whether the hook
has already run at this version. `version-script-commit`
**writes the stamp**, and it is only reached if the hook body got there
without failing. Split the two so a failing body never records and retries
next boot (this is projectbluefin/common#1137). The legacy `version-script`
records before the body runs; it is kept only for existing downstream callers.

```bash
set -euo pipefail
source /usr/lib/ublue/setup-services/libsetup.sh

# Resolve the interpreter up front so the `[[ -x ]]` check below is safe under
# `set -u` — the example used to reference ${BREW_BIN} without assigning it.
BREW_BIN="$(command -v brew 2>/dev/null || true)"

# Check ALL transient preconditions first.
if [[ ! -x "${BREW_BIN}" ]]; then
    echo "hook: brew not found, will retry on next login"
    exit 0   # ← exit 0 to retry; nothing committed yet
fi

# Read-only gate at the top: `|| exit 0` exits if already at this version.
version-script-check myfeature user 1 || exit 0

# ... your setup work ...

# Record success ONLY at the end, after the body ran. With `set -e` a failing
# step aborts here, so the version is never committed and the hook retries.
version-script-commit myfeature user 1
```

### Anti-pattern to avoid

```bash
# Legacy gate: version-script records the stamp BEFORE the body runs.
version-script myfeature user 1 || exit 0
# ... work that exits 1 ... — the stamp is already written, so the hook is
# permanently skipped on every later run.
```

Use `version-script-check` + `version-script-commit` instead. A body that
fails *before* `version-script-commit` must not record: keep transient
failures on `exit 0`, and add `set -e` so hard failures abort before the
commit.

### Work that depends on something the owner can change

The version check skips everything below it once the version is recorded. If a
workaround depends on state that can change later without a new image, such as
the BIOS version, put it **above** `version-script-check` so it is compared on
every boot. It must be safe to repeat: write only when missing, remove only when
present. Keep one-time cleanups below the check.

`10-framework.sh` does this for the Framework 13 Ryzen 7040 suspend rule. Below
the check, the rule was never removed after a BIOS update
(projectbluefin/common#2042). Test such a block by running the hook twice with
the same recorded state and changing the condition in between.

---

## Migrating a hook from bluefin to common

1. Copy the script verbatim to the corresponding hooks.d directory in common
2. Add `# shellcheck disable=SC1091` before the `source` line
3. Keep the same version number (do not bump); if the hook still uses the
   legacy `version-script`, switch it to `version-script-check` plus a
   `version-script-commit` at the end of the body
4. If the hook depends on icon SVGs, copy them to
   `system_files/shared/usr/share/icons/hicolor/scalable/actions/`
5. Open a PR in common
6. After common ships, file a follow-up issue in the downstream repo
   (`dakota` or `utah`) to delete the original if applicable

---

## Retiring obsolete hardware workarounds

When retiring a hardware workaround in a versioned hook, keep an explicit cleanup step (such as `rm -f` on the file or `rpm-ostree kargs --delete-if-present`) for machines that already ran an earlier version, and bump the hook's `version-script-check`/`version-script-commit` version so existing machines re-run once and clean up.

For example, `10-framework.sh` previously wrote `/etc/modprobe.d/alsa.conf` (`options snd-hda-intel index=1,0 model=auto,dell-headset-multi`) for AMD Framework 13. Modern kernels include native Realtek ALC295 quirks, and on kernels with `snd_pcsp` (such as Dakota) the forced `index=1,0` collides with slot 0 and prevents `snd_hda_intel` from probing (projectbluefin/common#1873). Removing the file when it still holds that exact line (a hand-written `alsa.conf` is kept) and bumping the hook version cleans up affected systems on the next boot.

---

## colormgr — preferred subcommands for ICC profile hooks

When writing user-session hooks that assign ICC profiles via `colormgr`:

```bash
# Find the built-in display device (first display device)
DEVICE_ID=$(colormgr get-devices-by-kind display 2>/dev/null \
    | awk '/Device ID:/ { print $NF; exit }')

# Find a profile by filename (more robust than parsing get-profiles)
PROFILE_ID=$(colormgr find-profile-by-filename "$ICC_PATH" 2>/dev/null \
    | awk '/Profile ID:/ { print $NF; exit }')

# Assign
colormgr device-add-profile "$DEVICE_ID" "$PROFILE_ID"
colormgr device-make-profile-default "$DEVICE_ID" "$PROFILE_ID"
```

**Why `get-devices-by-kind display`** instead of `get-devices | grep`: limits output to
display devices from the start; no false-positive matches on other device property lines.

**Why `find-profile-by-filename`** instead of `get-profiles | awk`: direct lookup by path;
immune to output format changes across colord versions.

**Note:** colord does NOT auto-assign ICC profiles from `/usr/share/color/icc/colord/`
via EDID matching unless the profile contains `EDID_model`/`EDID_md5` metadata tags.
DisplayCAL/ArgyllCMS-generated profiles typically lack these tags — a user-session hook
with `colormgr` is required for auto-assignment on these systems.
