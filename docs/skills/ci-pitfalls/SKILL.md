---
name: ci-pitfalls
version: "1.3"
last_updated: "2026-12-10"
id: ci-pitfalls
one_line_purpose: Diagnose CI gotchas and silent workflow failures across repos.
entry_point: docs/skills/ci-pitfalls/SKILL.md
category: ci-ops
mcp_compliance_level: partial
optimization_status: draft
status: active
dependencies: []
tags: [ci, workflows, github-actions, pitfalls]
description: >-
  CI gotchas across projectbluefin repos. Use when debugging silent CI failures,
  startup_failure, or workflow skip behavior.
metadata:
  type: reference
  context7-sources:
    - /actions/checkout
    - /github/codeql-action
    - /redhat-actions/buildah-build
    - /containers/skopeo
    - /renovatebot/renovate
---

# CI Pitfalls

This skill covers failure signatures; [CI tooling](../ci-tooling/SKILL.md)
owns workflow policy and [shell scripts](../shell-scripts/SKILL.md) owns
shell authoring and testability.

Validate a failure against the current workflow and upstream documentation;
an old incident does not establish present behavior.

## When to Use

- Debugging a CI failure that silently skips a gate or shows `startup_failure` with no error output
- A merge queue PR is stuck or a post-merge e2e gate never fires
- A Renovate PR passes all checks but never merges
- A `build.yml` push step fails with `image not known` or `UNAUTHORIZED`
- A ruleset blocks the merge queue with no matching check name

## When NOT to Use

- Policy and configuration (SHA pinning, floating-tag guard, pre-commit hooks) → [`ci-tooling.md`](../ci-tooling/SKILL.md)
- Shell script authoring and testability patterns → [`shell-scripts`](../shell-scripts/SKILL.md)

---

## Brewfile metadata validation must preserve the actual failure

`just check-brewfiles` runs `scripts/validate-brewfiles.sh`, the same entrypoint
as `.github/workflows/validate-brewfiles.yaml`. It checks every shared and OEM
(`ublue-os/oem/*/packages.Brewfile`) Brewfile, not only changed entries. The workflow also triggers for validator/test changes.
This is networked and syncs the declared taps, so it stays outside `just check`.

Sync the complete declared tap set before checking any package names. Per-file
tap setup makes bare-name resolution depend on traversal order: ChairLift adds
`projectbluefin/tap`, which also provides `bluefin-wallpapers-extra`, while
`ublue-os/tap` provides the other wallpaper casks.
Use fully qualified names in `artwork.Brewfile`; do not hide the collision by
isolating taps or skipping unchanged Brewfiles. Zed's Linux cask lives in
`ublue-os/tap`, not `ublue-os/experimental-tap`.

A tap-setup failure must fail validation before package checks. For package
failures, report the Brewfile and line, exact command, exit status, and captured
stdout/stderr, then continue to collect the remaining failures. Do not collapse
ambiguity, authentication, trust, network, and unavailable-cask errors into
"invalid or missing tap". Pass package names as arguments, never into `bash -c`.

The validator accepts literal `brew`/`cask` declarations (both quote styles,
indentation, comments, and inline options). Malformed or computed names fail
explicitly. `tap` lines must also be literal names; `trusted: true|false` is
the only accepted option, and anything else fails before `brew bundle` runs.
On `brew`/`cask` lines, `trusted:` may appear once, as the literal `true` or
`false`. A fully qualified entry from a non-`homebrew/*` tap must be
item-trusted or come from a tap declared `trusted: true` in the same Brewfile;
otherwise it fails with `third-party <type> <name> needs trusted: true` instead
of a generic `brew info` failure. Item-trusted entries get `brew trust` first.
This is a metadata check, not a complete Ruby DSL, Flatpak, installation,
checksum-download, or desktop-runtime test. It never installs
formulae or casks. Keep mock regression tests in `tests/test_validate_brewfiles.bats`
and retain real Homebrew validation in CI.

## Required checks must survive transient GitHub API failures

A merge queue re-runs every required check for each group, and a failure
ejects the PR and rebuilds the group, so flaky network calls multiply.

- **Tool installers.** `extractions/setup-just` lists
  `GET /repos/casey/just/releases` on every run, even with `just-version`
  set (it only skips the API on a tool-cache hit, and hosted runners start
  empty). Parallel merge groups exhausted the installation token's limit
  (`API rate limit exceeded for installation`). Install `just` with
  `taiki-e/install-action` (`tool: just`), which resolves from its bundled
  manifest and never calls the REST API.
- **Registry lookups.** `scripts/check-oci-refs.py` retries 429/5xx and
  rate-limit 403s, and also connection errors (`URLError`,
  `RemoteDisconnected`, timeouts). After retries it reports the ref as
  unverified instead of failing; only a definite missing tag fails.
- **Code-scanning uploads.** `build.yml` runs `bootc-build/scan-image`,
  which uploads SARIF with the installation token. A 429 there failed the
  required Build check on every open PR (#1878). The scan step may fail
  without failing the job, and a follow-up step fails unless the action
  both wrote `trivy-results.json` and parsed it into
  `scan-image-critical-findings.json`, so a crash or an unparsable report
  still fails closed.
- **Attestation storage.** `bootc-build/sign-and-publish` stores SBOM and
  provenance attestations with `GITHUB_TOKEN`, whose hourly budget busy
  periods exhaust (`Failed to persist attestation: API rate limit exceeded
  for installation`, #1802). The publish step gets one retry; before it, the
  wait step reads `gh api rate_limit` and sleeps until the window resets
  (bounded to about an hour). Never make signing or attestation fail-open.

Classify a red merge-group check by its log before re-queueing. An
infrastructure failure gets a re-run of the failed job, not a code change.

## Registry checks must handle socket timeouts

`scripts/check-oci-refs.py` applies a per-request socket timeout (`REQUEST_TIMEOUT_SECONDS`).
Both opening a connection and reading its response can time out; catch
`URLError` and `TimeoutError` inside the existing retry loop. Exhausted
transient retries return unknown (`None`), not missing (`False`); HTTP 401
and non-rate-limit 403 on a manifest still fail immediately. A 403 from
`ghcr.io/token` is how GHCR denies an anonymous token for an image that does
not exist, so it means missing. Manifest `HEAD` requests need an `Accept`
header listing the OCI index and manifest types: without one GHCR answers 404
even for tags that exist. Run the complete
`tests/test_check_oci_refs.py` module and exercise a stalled local HTTP server
when changing this path. A test that only checks the timeout argument does
not cover recovery or exhaustion.

## Red Flags

- A PR targets `testing` but the branch was created from `main`
- A reusable workflow job shows `startup_failure` with no error output (check caller `permissions:`)
- A `workflow_run`-triggered gate silently never fires (name mismatch)
- A Renovate PR passes all checks but never merges (check `autoMergeRequest`)
- A merge queue PR is stuck with no matching check name (ruleset check name drift)
- A merge-group check fails in an install or network step on unrelated PRs at the same minute (API rate limit or transient disconnect)

---

## Verification

- [ ] For `.github/workflows/` changes, run `pre-commit run --all-files` and `actionlint .github/workflows/*.yml`
- [ ] If a pitfall describes GitHub Actions behavior (workflow_run, merge_group, permissions inheritance, app token), verify it against Context7 and record the library ID in frontmatter
- [ ] If a pitfall describes Renovate behavior (platformAutomerge, automerge API), verify it against Context7
- [ ] If a pitfall describes buildah/podman/cosign behavior, verify it against Context7
- [ ] Confirm the "Fix already in place" steps still exist in the workflow files they reference — do not document a fix that has been removed

## References

| File | Contents |
|---|---|
| [pr-and-branch.md](references/pr-and-branch.md) | Branch-from-target rule, bulk SHA bump regex trap, actions PR consumer validation evidence format |
| [permissions-and-triggers.md](references/permissions-and-triggers.md) | Caller-level permissions starvation, workflow_run name matching, merge_group + upload-sarif ref failure |
| [build-and-push.md](references/build-and-push.md) | Rootless buildah vs root podman storage, GHCR login required before cosign signing |
| [automerge-and-rulesets.md](references/automerge-and-rulesets.md) | Renovate platform auto-merge, merge queue check names, and App-token repository scoping |
