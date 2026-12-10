# Bug-fix verification

> **Preview only.** The lifecycle bot currently runs read-only (`apply: false`
> in `.github/workflows/issue-lifecycle.yml`): it does not add or remove labels,
> post comments or close issues yet. Until a maintainer enables it, replies
> below have no automatic effect and a maintainer acts on them by hand. Remove
> this note in the change that turns `apply` on.

When a maintainer accepts a bug report and the fix merges, the shared
verify-after-ship lifecycle tracks delivery and asks the reporter to confirm.
It manages only two labels: `awaiting-release` and `needs-verification`. Prow
owns triage, kind and every other label.

## Delivery receipt

A maintainer (a human, never the bot) records the receipt in an issue comment
before selecting `needs-verification`:

```text
Fix revision: <full 40-hex merge commit SHA>
Release/build: <https:// URL of the image build or release that contains the fix>
Package: <package or image that carries the change>
Version: <installed version or image tag containing the fix>
Verify: <what the reporter should try>
```

A merged pull request alone is not delivery. Common reaches users through the
OS image builds that consume it. Image-installed helpers need the affected
image to deliver them, so a maintainer confirms helper delivery separately and
names the image when it applies.

## Reporter verification

The reporter replies `Confirmed fixed` or `Still broken` to the request. Only
the original reporter's reply counts. `Confirmed fixed` closes the report. After
14 days without a reply the status tells a maintainer they may close the report;
the bot never closes an expired report on its own.
