# Lab Testing — Methodology Reference

Detailed procedures referenced from [`../SKILL.md`](../SKILL.md). Read the top-level skill first for when/how to post results; come here for the step-by-step mechanics of golden disks, live toggle testing, firing up variants, and reading journal output.

## Contents

- [Golden disk status and build times](#golden-disk-status-and-build-times)
- [Live channel-switch methodology (production-accurate rebase testing)](#live-channel-switch-methodology-production-accurate-rebase-testing)
- [How to fire up all three variants](#how-to-fire-up-all-three-variants)
- [What to look for in journal output](#what-to-look-for-in-journal-output)
- [Quick-start: submit smoke+system for a PR](#quick-start-submit-smoke+system-for-a-pr)

---

## Golden disk status and build times

| Variant | GHCR image tag | Golden disk dir | Build needed? | Approx time |
|---|---|---|---|---|
| `dakota` | built from BST on ghost | `/var/tmp/dakota-golden/<tag>/` | ⏳ needs BST build | ~10 min warm cache, ~45 min cold |
| `utah:testing` | `ghcr.io/projectbluefin/utah:testing` | `/var/tmp/utah-golden/testing/` | ⚠️ built by `ensure-disk` on demand | ~20 min first time |

**Key distinction — `image` vs `image-tag` in `bib-build-and-push:ensure-disk`:**

```
image      = full GHCR ref including tag (e.g. ghcr.io/projectbluefin/utah:testing)
               Used for: podman pull, BIB build source, skopeo digest check
image-tag  = golden disk directory name only (e.g. testing)
               Used for: /var/tmp/utah-golden/<image-tag>/disk.raw path
```

These are NOT the same. Passing `image: ghcr.io/projectbluefin/utah` without a tag
causes `podman pull` to attempt `:latest` which does not exist on projectbluefin images.
Always pass the full `image` ref with tag to `ensure-disk`.

The `bib-disk-check` step auto-appends `image-tag` to `image` when `image` has no `:` separator,
but `bib-img-pull` uses `image` verbatim — so always include the tag in `image`.

BST cache kept warm by `bst-cache-warm` CronWorkflow (every 6h on ghost).
The last successful nightly build is the benchmark: if it ran < 6h ago, dakota builds fast.

## Live channel-switch methodology (production-accurate rebase testing)

**Purpose:** Verify that switching image channels via `bootc switch` works correctly
for real production users — not by testing with a pre-baked testing disk, but by starting
from a **stable** VM and rebasing live to **testing** exactly as a user would.

### Why this matters

There are two approaches to testing channel switching:

| Approach | Start | Switch to | What it proves |
|---|---|---|---|
| **Disk-bake test** | `:testing` golden disk | `:stable` | Mechanics work; not production flow |
| **Live switch test** ✅ | `:stable` golden disk | `:testing` (live GHCR pull) | Production user experience |

The live switch test is the correct methodology because:
- The `:testing` image is pulled live from GHCR during the test — not from a local cache
- It exercises `--enforce-container-sigpolicy` against the real production cosign signatures
### Live toggle workflow pattern

Inspect the deployed `toggle-testing-rebase` WorkflowTemplate before using it
with stable as the starting point. The workflow exercises live channel switches
via `bootc switch` and verifies image signatures against GHCR:

```yaml
# stable → testing → stable (production user flow)
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  generateName: toggle-live-utah-
  namespace: argo
spec:
  workflowTemplateRef:
    name: toggle-testing-rebase
  arguments:
    parameters:
    - name: image
      value: ghcr.io/projectbluefin/utah         # base for collect-evidence expected-image
    - name: disk-image
      value: ghcr.io/projectbluefin/utah:stable  # full ref for ensure-disk/bib-img-pull
    - name: start-tag
      value: stable                              # golden disk dir + image-info tag
    - name: target-tag
      value: testing                             # what toggle-testing switches TO
    - name: namespace
      value: bluefin-test
```

### Required workflow behavior (step by step)

```
1. ensure-disk    → build/verify golden disk from :stable (BIB, ~20 min first run)
2. provision-vm   → btrfs reflink clone (~32ms), boot VM with stable image
3. pre-state      → collect-evidence: bootc status shows booted=stable ✓
4. toggle-to-target →
   a. Switch channels via bootc switch
   b. Verify: bootc status shows staged=testing (live pull from GHCR)
5. reboot-forward → VM reboots into the newly staged :testing image
6. verify-on-target → collect-evidence: bootc status shows booted=testing ✓
7. toggle-back    → same process, testing → stable (tests the reverse direction)
8. reboot-backward → VM reboots back to :stable
9. verify-on-start → collect-evidence: bootc status shows booted=stable ✓
10. teardown      → delete VM + disk.raw
```

### Required channel-switch evidence

For each VM, per direction (forward + backward):
- **bootc switch**: does `bootc switch --enforce-container-sigpolicy <image>:<tag>` succeed?
- **Post-reboot state**: does `bootc status` show the correct booted image after reboot?
### Image tag mapping

| Starting tag | Switches to | Channel |
|---|---|---|
| `stable` or `latest` | `testing` | stable → testing |
| `testing` | `stable` | testing → stable |

Channel transitions use standard `bootc switch --enforce-container-sigpolicy <image>:<tag>` targets.
### Coverage matrix

Run live toggle workflows alongside `dakota-qa-pipeline` for full coverage; the
`ghost-heavy-compute` mutex serialises BIB builds safely.

## How to fire up variants

Load the personal `lab-test` skill for the full workflow YAML.
From the Argo MCP, the pattern is:

```
1. argo_lint_workflow   → validate manifest
2. argo_submit_workflow → submit (dakota / utah in parallel)
3. argo_get_workflow    → poll status
4. argo_logs_workflow   → collect journal output — MUST do while Running or immediately on Succeeded
```

### Check for existing log-scan workflows before submitting

Log-scan workflows run automatically (nightly and from CI). Before submitting a
new one, check if a recent run already has the data you need:

```bash
# kubectl is available on the local machine — use it to list + sort by age
kubectl get workflows -n argo --sort-by='.metadata.creationTimestamp' -o json \
  | python3 -c "
import json, sys
for w in sorted(json.load(sys.stdin)['items'],
                key=lambda x: x['metadata'].get('creationTimestamp',''),
                reverse=True)[:20]:
    print(w['status'].get('phase','?'), w['metadata']['creationTimestamp'], w['metadata']['name'])
"
```

`argo_list_workflows` returns a count but not names — use the kubectl command
above to get actual workflow names. `argo_get_workflow` then resolves the detail.

### Polling — do NOT use argo_wait_workflow

`argo_wait_workflow` issues a blocking MCP call that times out before most
workflows complete. Use `argo_get_workflow` to poll instead:

```
argo_get_workflow name=<workflow> namespace=argo
  → check nodeSummary.running / .succeeded counts and phase field
  → repeat every few minutes until phase = Succeeded or Failed
```

## What to look for in journal output

The `collect-logs` step runs:
- `systemctl --failed --no-pager` — any failed units
- `journalctl -p warning -b --no-pager -n 300` — warnings and above from boot

**Expected noise (safe to ignore in QEMU):**
- `nvidia-persistenced.service`, `ublue-nvctk-cdi.service` — require physical GPU
- `systemd-oomd.service`, `systemd-oomd.socket` — require `/proc/pressure/` (PSI), absent in QEMU

**Anything else in `systemctl --failed`** = real bug in the image or common layer.
File an issue in the owning repo (`common`, `dakota`, or `utah`).

> ⚠️ **Always check `systemctl is-enabled` in the baseline.** A clean boot and empty `systemctl --failed` does NOT mean the service is working — it may simply not be enabled. If a unit is disabled, it never runs and produces no journal output. This is silent: no errors, no warnings, just a no-op.
>
> ```bash
> systemctl is-enabled <unit-name>.service
> # "disabled" means it will never run at boot regardless of WantedBy
> ```
>
> If the service is disabled in the baseline, the review must also confirm there is a preset file or explicit `WantedBy=` + want symlink that will enable it in the built image. A unit file shipping without an enable mechanism means the change does nothing for users until the preset is also present.
>
> **Common scenario:** a preset file is added in the same or a prior PR but the current testing image was built before it merged — the service appears disabled in the lab even though the preset is correct in source. Always cross-check the preset file in the repo against the running image state.

## Quick-start: submit smoke+system for a PR

Copy-paste these to submit targeted lab tests. Always lint first with `argo-mcp-lint_workflow` before submitting.

### systemd unit / shared script — all variants

Submit one per variant. Use `smoke` suite for a fast first pass; add `system` if you need full bootc contract verification.

```yaml
# utah:testing — smoke + system
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  generateName: pr-lab-utah-
  namespace: argo
spec:
  workflowTemplateRef:
    name: bluefin-qa-pipeline
  arguments:
    parameters:
    - name: image
      value: ghcr.io/projectbluefin/utah
    - name: image-tag
      value: testing
    - name: suites
      value: smoke,system
    - name: namespace
      value: bluefin-test
```

### NVIDIA overlay — non-nvidia baseline check

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  generateName: pr-lab-nvidia-baseline-
  namespace: argo
spec:
  workflowTemplateRef:
    name: bluefin-qa-pipeline
  arguments:
    parameters:
    - name: image
      value: ghcr.io/projectbluefin/utah
    - name: image-tag
      value: testing
    - name: suites
      value: smoke
    - name: namespace
      value: bluefin-test
```

> ⚠️ This only confirms the nvidia service is absent on non-nvidia images (correct). To verify the actual change, run on an nvidia-enabled image variant (e.g., `dakota-nvidia`) after merge.

### Log collection pattern

Poll and collect logs immediately — log pods are recycled after workflow completion, **including Failed workflows**. If you wait until after the workflow object is archived, the failure diagnostics are gone.

```bash
# Poll until Succeeded/Failed
argo_get_workflow name=<workflow-name> namespace=argo

# Collect WHILE Running or immediately after Succeeded/Failed
argo_logs_workflow name=<workflow-name> namespace=argo

# Key commands to run inside the VM (via workflow steps or virsh guest-exec):
systemctl --failed --no-pager
journalctl -p warning -b --no-pager -n 200
systemctl is-enabled <unit-name>.service
systemctl cat <unit-name>.service
```

> ⚠️ Do NOT use `argo_wait_workflow` — it issues a blocking MCP call that times out before most workflows complete. Use `argo_get_workflow` to poll.

### Stale image gotcha

If the containerdisk was built before a recent PR merged, new files from that PR won't be present even though they're in the source. Always cross-check:

```bash
# Check when the current testing image was built
skopeo inspect docker://ghcr.io/projectbluefin/dakota:testing | jq '.Created'

# Cross-check: when did the PR that added the file merge?
gh pr view <N> --repo projectbluefin/common --json mergedAt
```

If the containerdisk predates the PR, the lab baseline is stale. Wait for a rebuild (nightly at 02:00 UTC) or note it clearly in the report.

---
