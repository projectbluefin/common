---
name: submodule-boundary
version: "1.2"
last_updated: "2026-12-09"
id: submodule-boundary
one_line_purpose: Decide where a system_files change belongs across variants.
entry_point: docs/skills/submodule-boundary.md
category: meta
mcp_compliance_level: partial
optimization_status: draft
status: active
dependencies: []
tags: [submodules, git, architecture]
description: >-
  system_files scope boundary. Use when editing system_files/shared/,
  bluefin/, or deciding where a system file change belongs.
metadata:
  type: reference
---

# system_files scope — what is editable where

## Summary

`system_files/shared/` is now a **directly tracked directory** in this repo. It was previously a read-only bind from the `aurorafin-shared` submodule, but that dependency has been severed. You can now edit files in `system_files/shared/` directly in PRs to this repo.

`system_files/bluefin/` remains the editable path for Bluefin-specific config.

## Editable paths

| Path | Editable? | Notes |
|---|---|---|
| `system_files/shared/**` | ✅ Yes | Directly tracked — edit here |
| `system_files/bluefin/**` | ✅ Yes | Bluefin-specific config |
| `bluefin-branding/**` | ❌ No | Submodule — `projectbluefin/branding` |

## What changed

Previously, `system_files/shared/` was materialized from a `ublue-os/aurorafin-shared` git submodule. The `validate.yml` workflow enforced that `system_files/shared/` could not be edited directly. **That constraint is gone.** The submodule has been removed and the files are now owned here.

## Submodule that remains

Only `bluefin-branding` remains as a submodule:
```
bluefin-branding → projectbluefin/branding (wallpapers, logos)
```

## Local testing without a full build

Use `just overlay` to test `system_files/` changes as a systemd-sysext on a running Bluefin system, without building the full OCI image. See [`containerfile/SKILL.md`](containerfile/SKILL.md) for the full recipe, SELinux requirements, and activation steps.

## PipeWire drop-ins

Keep disabled PipeWire `.conf.d` overrides parseable. A comment-only file
causes an `Invalid argument` load error at session startup. The shared
`usr/share/pipewire/pipewire-pulse.conf.d/50-bluefin-bt-switch.conf` keeps an
empty `pulse.cmd = [ ]` so automatic audio switching stays opt-in without
the load error. Keep the `module-switch-on-connect` example commented out;
enabling it by default would override the user's selected audio output again.

Source: [PipeWire configuration, PulseAudio commands](https://docs.pipewire.org/page_man_pipewire-pulse_conf_5.html).

### Verification

With PipeWire's `pw-config` installed, run from the repository root:

```bash
pw-config -p "$PWD/system_files/shared/usr/share/pipewire/pipewire-pulse.conf.d" \
  -n 50-bluefin-bt-switch.conf list
```

Confirm the file loads without an error. On a running image, check
`journalctl --user -b -u pipewire-pulse` after restarting the user session;
the drop-in must not produce a load warning or enable automatic switching.

## Dakota exclusion pattern

`system_files/shared/` flows into **bluefin, bluefin-lts, and dakota** via the common OCI context. Dakota's `elements/bluefin/common.bst` does a plain `cp -r system_files/shared/usr/` — it receives everything.

### Shared Ghostty profile

Common owns the canonical Ghostty profile at
`system_files/shared/etc/skel/.config/ghostty/config.ghostty`, including the
`theme = light:Catppuccin Latte,dark:Catppuccin Mocha` light/dark default so
consuming images (Dakota, Utah) do not need downstream theme patches. Any
remaining Dakota-only overrides against `common` live as patches in Dakota's
`elements/bluefin/common.bst`, not as separate canonical config files.

If a file should **not** appear in dakota or utah (e.g., a migration aid that only applies to users rebasing from legacy-rechunk images), it does not belong in common. Classic bluefin and bluefin-lts vendor common into their own repositories since 2026-11-16; put classic-only files there.

## Removed classic-only files

[common#1817](https://github.com/projectbluefin/common/issues/1817) removed these files from common outright. Only classic bluefin and bluefin-lts used them, and those images carry their own vendored copies:

- `rechunker-group-fix` (`usr/bin/rechunker-group-fix`, `rechunker-group-fix.service`, `00-rechunker-group-fix.preset`), a migration aid that synced `/usr/lib/group` entries into gshadow for rebases from legacy rechunk-based (`nss-altfiles`) images
- the `system-update`, `discourse` and `documentation` launchers, which duplicate Control Center on dakota and utah, and their `ublue-update`, `ublue-discourse` and `ublue-docs` icons

The matching `rm -f` lines in dakota's `common.bst` and utah's `scripts/configure-services.sh` are now no-ops and can be dropped.

**Future agents:** To change the rechunker service ordering or script behavior, edit the vendored copies in bluefin or bluefin-lts. Do not re-add them to common.

## Verification

Re-derive Dakota's default branch and inspect how `elements/bluefin/common.bst` consumes `common` (patches and file exclusions):

```bash
branch="$(gh api repos/projectbluefin/dakota --jq .default_branch)"
gh api "repos/projectbluefin/dakota/contents/elements/bluefin/common.bst?ref=${branch}" \
  --jq .content | base64 -d
```
