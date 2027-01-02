# Service Mechanics — brew-lifecycle

Part of [brew-lifecycle](../SKILL.md) — how brew-preinstall.service works, state file format, the per-login flow, the long-time-user removal scenario, Report a Problem integration, variant-specific Brewfiles, merging order, and path conventions.

---

## How brew-preinstall works

**Brew is not installed in the OCI image.** The Containerfile is Alpine-based
and only assembles `/out/` directories (wallpapers, completions, udev rules,
binaries). The image ships the Brewfiles and the `brew-preinstall.service`
systemd unit. The actual brew packages are installed at **first user login**.

### Service

`brew-preinstall.service` is a user-level oneshot pulled in by
`graphical-session.target`. It explicitly runs after that target and
`ublue-user-setup.service`, uses `background.slice`, and lowers its I/O weight.
Keep the explicit `After=graphical-session.target` ordering: systemd target
units automatically complement wanted units with `After=` unless the wanted
unit supplies the inverse ordering, so omitting it puts the Homebrew pass on the
critical path for GNOME's generated application units. See
[`systemd.target`](https://www.freedesktop.org/software/systemd/man/latest/systemd.target.html#Automatic%20Dependencies).

User managers cannot depend on the system manager's `network-online.target`.
The service starts after the graphical session and relies on its bounded
`Restart=on-failure` policy when connectivity is not ready. The image ships
global enablement policy in `usr/lib/systemd/user-preset/01-brew-preinstall.preset`.
Shipping that file alone does not activate the unit: the consuming image must
apply the user preset or install the equivalent graphical-session wants link.
Check `systemctl --global is-enabled brew-preinstall.service` in the composed
image before relying on login reconciliation. Source: systemd `docs/PRESET.md`,
"The Logic". The service only runs when brew is installed at
`/home/linuxbrew/.linuxbrew/bin/brew`.

A global enable also reaches GDM's user managers. GDM 49+ runs its greeter and
initial-setup sessions as transient `gdm-*` accounts (HOME under
`/run/gdm/home/`) that are not `@system` users and cannot write the shared
prefix, so the script exits 0 for those sessions before any tap or bundle work.

Homebrew allows one owner per prefix. Every other user can run what the prefix
installed but cannot tap, bundle or uninstall, so the script also exits 0, with
a "belongs to ... skipping" line, when the logged-in user does not own
`/home/linuxbrew/.linuxbrew`. The owner's login applies the OS packages for
everyone. Which user owns the prefix is decided by the image (for example
ublue-os/brew's `brew-setup.service`), not by this service.

### State file

`~/.local/share/ublue-os/brew-preinstall-state.json`
```json
{
  "hash": "<sha256 of all Brewfiles combined>",
  "packages": ["formula1"],
  "casks": ["cask1"]
}
```

State files created before cask management have no `casks` key. They are read
as an empty cask list and require no migration. The `packages` and `casks`
arrays contain declarations Bluefin owns, not every declaration in the current
Brewfiles.

### On every login

1. Tap and trust every `tap` line declared across all Brewfiles (idempotent;
   runs before the migration gate and the hash early-exit because `brew bundle
   cleanup` resets the global trust store).
2. Migrate a stranded legacy `frostyard/tap/chairlift` or
   `ublue-os/tap/chairlift` cask to the rebranded
   `projectbluefin/tap/chairlift` if the rebranded cask is in a managed
   Brewfile and a non-`projectbluefin/tap` chairlift receipt is installed (see
   the ChairLift lifecycle and config ownership section below). The step 5
   snapshot is taken and persisted before the uninstall, without the legacy
   cask, so a run that stops anywhere after it is resumed. A failed
   uninstall exits 1 before the state file is written; a successful migration is a
   no-op on subsequent runs because the installed cask now matches
   `projectbluefin/tap`.
3. Hash all `preinstall.d/*.Brewfile` files combined.
4. Compare to stored hash. **Identical → fast exit**, nothing touched —
   unless step 2 just migrated, or an unfinished run left a pending record for
   the same hash. In both cases continue to step 5 so the bundle runs.
5. **Different, or continued from step 4:** snapshot installed formulae and casks, then run
   `brew bundle --file=` on each Brewfile (idempotent). A declaration already
   installed in the snapshot remains user-owned unless it was already present
   in the previous managed state. A new declaration absent from the snapshot
   becomes managed after the successful bundle pass.
   The snapshot is persisted to `brew-preinstall-pending.json` keyed by the
   current hash and reused if a later run retries the same hash, so packages
   installed by a partially failed bundle are not misread as user-owned. It is
   deleted once the run reaches the state write.
   Continue through independent Brewfiles, but exit before removals and state
   writes if any bundle fails.
6. Diff previous formula and cask sets (from state JSON) against the current
   declarations (from Brewfiles). Uninstall dropped entries only if
   `brew list --formula` or `brew list --cask` confirms they are installed.
7. If any uninstall fails, exit before the state write so the removal is
   retried on the next service run.
8. Write the new hash, formula list, and cask list atomically (tmp + mv).

**The service is content-addressed, not version-numbered.** Never bump a
counter to propagate a Brewfile change — just edit the file. The hash change
triggers re-run automatically.

**Safety rule:** the uninstall step only removes packages that were in the
*previous managed state file*. If a user independently ran `brew install inxi`
themselves before `inxi` appeared in a managed Brewfile, the pre-bundle
snapshot keeps it out of managed state and a later Brewfile removal will never
touch it.

### What happens to long-time users on a package removal

Example: user has been running Bluefin since before `inxi`/`nvtop` were removed.
Their state file lists them in `packages`. On next login after the OS update:

1. Hash changes (Brewfile content changed) → triggers
2. `brew bundle` runs new 11-package list (no-ops for already-installed)
3. Diff: `previous = [..., inxi, nvtop, ...]`, `current = [...]` → `removed = [inxi, nvtop]`
4. `brew list inxi` → installed → `brew uninstall inxi --ignore-dependencies`
5. `brew list nvtop` → installed → `brew uninstall nvtop --ignore-dependencies`
6. State file updated with the new hash and managed formula/cask lists

Result: packages are **silently removed on the next login**. No prompt.

---

## Adding and removing packages — the exact steps

### Add a variant-specific Brewfile

Downstream repos can ship their own Brewfiles by dropping `*.Brewfile` files
into the same `preinstall.d/` directory in `system_files/<variant>/`. All
`*.Brewfile` files in the directory are hashed, bundled, and tracked together.

### ChairLift lifecycle and config ownership

ChairLift is a managed cask installed for every user from
`system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/chairlift.Brewfile`.
Keep both lines load-bearing:

```ruby
tap "projectbluefin/tap", trusted: true
cask "projectbluefin/tap/chairlift"
```

Homebrew 6 requires `trusted: true` for the tap, and the cask must remain
pinned upstream in `projectbluefin/tap`, which tracks
`projectbluefin/chairlift` releases.

Machines with ChairLift installed from a legacy tap (`frostyard/tap/chairlift`
or `ublue-os/tap/chairlift`) are migrated by `brew-preinstall` *before* the
content-addressed hash check, so a previously stamped unchanged hash cannot
permanently strand an existing legacy receipt. The migration runs on every
login when the rebranded cask is in the managed Brewfile and a
non-`projectbluefin/tap` chairlift is installed: it uninstalls the legacy cask
by its qualified name and lets the bundle install
`projectbluefin/tap/chairlift`. Once the installed cask matches
`projectbluefin/tap`, subsequent runs are no-ops gated on the same
installed-state check. A failed uninstall aborts the run with exit 1 and
leaves the previous state hash untouched so the next login retries.
A successful migration always reaches `brew bundle`, even with an unchanged
hash. Only `frostyard/tap` is untapped, and only after every bundle succeeds;
`ublue-os/tap` stays for other Brewfiles. If a bundle fails and no chairlift
is installed afterwards, the legacy cask is reinstalled from its still-present
tap before exit 1, so the next login's gate sees it and retries the migration.
If that reinstall fails too, or the run is killed after the uninstall, the
pending inventory written before the uninstall makes the next login run the
bundle again, even with an unchanged hash.
Detection must read *installed* state only (`brew info --json=v2 --installed`,
which enumerates the Caskroom and resolves each entry from its own installed
caskfile): once several taps are present, the bare token `chairlift` is
ambiguous, so `brew info --cask chairlift` and `brew list --cask chairlift`
either error or answer for the new, uninstalled cask. Because the gate runs
every login, that inventory query is only issued when
`$HOMEBREW_PREFIX/Caskroom/chairlift` exists. If the query itself fails, the
run logs `warning: brew info --installed failed` and skips the migration for
that run; the next login retries it. An inconclusive installed tap migrates
rather than skips — the bundle that runs immediately afterwards repairs a
redundant uninstall, while a skipped migration strands the user on the legacy
tap with the hash already stamped.

Bluefin owns the maintainer defaults at `/usr/share/chairlift/config.yml`
(`system_files/shared/usr/share/chairlift/config.yml` in this repo). Admins own
`/etc/chairlift/config.yml`; never overwrite that path from image content,
setup services, or brew lifecycle code.

ChairLift treats unknown config keys as schema errors and disables the whole
application. `tests/check-chairlift-config` fetches the page, group, and field
schema from the ChairLift release the cask pins — one constant,
`CHAIRLIFT_SCHEMA_REF`, builds every upstream URL — and fails closed when
Bluefin's config drifts. It also fetches `projectbluefin/homebrew-tap`'s
`Casks/chairlift.rb` and fails whenever `CHAIRLIFT_SCHEMA_REF` disagrees with
the version the cask installs, so the pin cannot silently fall behind after a
cask release. Validating against upstream `main` instead would false-green on a
key the shipped binary rejects, which is the exact outcome the gate exists to
prevent. It needs network, so it is **not** part of `just check`;
`.github/workflows/validate-chairlift-config.yaml` owns it with path-filtered
`pull_request` and `main` `push` triggers plus a weekly cron, and
`.github/workflows/ci-alert.yml` opens an alert issue automatically whenever a
scheduled run fails on `main` (and closes it when the pin-bump PR runs green on
`main`). `test_just_check_stays_hermetic` enforces that `just check` stays
offline by walking the whole `check` recipe closure — the recipe body and every
recipe it depends on, not just the header line — so wiring the validator
anywhere under `check` fails the unit tests. Run the validator whenever the
cask, config, or upstream schema assumptions change.

Bootc staging is authenticated and stage-only. The image ships the fixed
`/usr/libexec/bootc-update-stage` helper and a PolicyKit action requiring admin
authentication. The helper runs plain `bootc upgrade` and nothing else:

| Flag | Why it is banned |
|---|---|
| `--apply`, `--soft-reboot` | Reboot the machine; when to reboot is the user's call |
| `--download-only` | Locks finalization, so the update does **not** apply on the next reboot, and re-locks a deployment uupd had already staged for shutdown |
| `--from-downloaded` | Only unlocks an existing download; never checks the registry |

Plain `bootc upgrade` fetches the update, queues it as a staged deployment, and
lets `ostree-finalize-staged` apply it at the user's next ordinary shutdown —
which is what ChairLift's UI reports after it re-reads `bootc status` and finds
a staged deployment. The helper must not suppress progress output (ChairLift
streams its merged stdout+stderr) or forward caller arguments into bootc.

### System-wide desktop integration

The cask installs the desktop entry and the two icons under the *installing*
user's `~/.local/share`. Homebrew uses a single shared prefix on Bluefin, so
for every subsequent user `brew bundle` sees the cask already installed, skips
it, and those users never get a launcher or an icon — managed casks with
user-scope artifacts are first-user-wins.

`common` closes that gap by shipping the same upstream artifacts image-side:

| Path | Source |
|---|---|
| `/usr/share/applications/io.projectbluefin.chairlift.desktop` | upstream `data/io.projectbluefin.chairlift.desktop`, `Exec=` rewritten to the absolute wrapper path and `Bluefin` dropped from `Keywords=` |
| `/usr/share/icons/hicolor/scalable/apps/io.projectbluefin.chairlift.svg` | upstream, verbatim |
| `/usr/share/icons/hicolor/symbolic/apps/io.projectbluefin.chairlift-symbolic.svg` | upstream, verbatim |

All three are vendored from ChairLift v26.12.11 (GPL-3.0,
`projectbluefin/chairlift`) and must be refreshed from the tag the cask pins
whenever it is bumped. The two icons are byte-identical to upstream, so the
claim is checkable:

```bash
BASE=https://raw.githubusercontent.com/projectbluefin/chairlift/v26.12.11/data/icons/hicolor
cd system_files/shared/usr/share/icons/hicolor
for icon in scalable/apps/io.projectbluefin.chairlift.svg \
            symbolic/apps/io.projectbluefin.chairlift-symbolic.svg; do
  diff <(curl -fsSL "$BASE/$icon") "$icon" && echo "ok $icon"
done
```

To keep them that way they are excluded from `end-of-file-fixer` and
`check-added-large-files` in `.pre-commit-config.yaml`: vendored assets are
not re-encoded, and earlier releases shipped scalable icons without a trailing
newline and over the 500 KiB default. `Exec` points at
`/home/linuxbrew/.linuxbrew/bin/chairlift-wrapper`: the wrapper sets up the
Homebrew environment that a GDM-launched session PATH lacks, and `/var/home` is
the real path (`/home` is a symlink on bootc systems). The per-user copies the
cask still writes for the first user are harmless duplicates of the same entry.

`bluefin-report` has the same first-user-only cask artifacts, so `common` also
ships its launcher image-side:

| Path | Source |
|---|---|
| `/usr/share/applications/io.projectbluefin.Report.desktop` | upstream `data/io.projectbluefin.Report.desktop`, `Exec=` rewritten to `/home/linuxbrew/.linuxbrew/bin/bluefin-report-wrapper` |
| `/usr/share/icons/hicolor/scalable/apps/io.projectbluefin.Report.svg` | upstream, verbatim |
| `/usr/share/icons/hicolor/symbolic/apps/io.projectbluefin.Report-symbolic.svg` | upstream, verbatim |

These are vendored from bluefin-report 26.11.2 (Apache-2.0,
`projectbluefin/bluefin-report`); refresh them from the tag the
`projectbluefin/tap/bluefin-report` cask pins whenever it is bumped. The
wrapper puts Homebrew's `gh` on PATH for menu launches.

### Root-owned system files from the release archive

ChairLift is distributed only through the cask, and a cask cannot install
root-owned files. The pkexec helper, the PolicyKit policy that authorizes it,
and the GSettings schemas therefore come from the image, and common is the
shared layer every image consumes. The common `Containerfile` build stage
downloads `chairlift_<version>_linux_${TARGETARCH}.tar.gz`, `checksums.txt` and
`checksums.txt.sigstore.json` from the pinned release. `cosign verify-blob`
(cosign copied from the digest-pinned `ghcr.io/sigstore/cosign/cosign` image)
must accept the bundle for exactly this signer and issuer:

```text
--certificate-identity  https://github.com/projectbluefin/chairlift/.github/workflows/release.yml@refs/tags/${CHAIRLIFT_RELEASE}
--certificate-oidc-issuer https://token.actions.githubusercontent.com
```

Only then is the archive's own line (exact filename match) taken from
`checksums.txt` and checked with `sha256sum -c`. The build extracts only these
members and installs them into `/out/shared`:

| Image path | Mode | Archive member |
|---|---|---|
| `/usr/bin/chairlift-helper` | 0755 | `chairlift-helper` |
| `/usr/share/polkit-1/actions/io.projectbluefin.chairlift.ublue.policy` | 0644 | `data/io.projectbluefin.chairlift.ublue.policy` |
| `/usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.livery.gschema.xml` | 0644 | `data/io.projectbluefin.chairlift.livery.gschema.xml` |
| `/usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.updates.gschema.xml` | 0644 | `data/io.projectbluefin.chairlift.updates.gschema.xml` |
| `/usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.firstrun.gschema.xml` | 0644 | `data/io.projectbluefin.chairlift.firstrun.gschema.xml` |
| `/usr/share/glib-2.0/schemas/io.projectbluefin.chairlift.printers.gschema.xml` | 0644 | `data/io.projectbluefin.chairlift.printers.gschema.xml` |

The build fails on a bad or foreign signature (including one made for a
different tag), a checksum mismatch, a `checksums.txt` without exactly one
entry for the archive, an architecture other than amd64/arm64, a missing
archive member, and a policy whose `org.freedesktop.policykit.exec.path` names
anything but `/usr/bin/chairlift-helper`. The GUI binary, the desktop file and
icons (see above), the updex helper and its policy are not installed from the
archive; the bootc policy ships from `system_files` with `bootc-update-stage`.
The composed image runs `glib-compile-schemas /usr/share/glib-2.0/schemas` after
overlaying the shared files so GSettings can load the schemas (`pr-e2e.yml`
does the same). Downstream images carry no ChairLift pin of their own.

To bump, change `ARG CHAIRLIFT_RELEASE`; nothing else. Renovate tracks it
(`projectbluefin/chairlift`, prereleases included, regex versioning so
`alpha.N` ordering is kept) and opens that one-line PR, which automerges
once CI checks pass. The cosign image is a
`COPY --from=` pin that Renovate's built-in `dockerfile` manager keeps current.
This pin is independent of `CHAIRLIFT_SCHEMA_REF`, which follows the cask.

The two pins can point at different ChairLift releases, and that is expected
rather than a fault. `CHAIRLIFT_RELEASE` is the release whose Linux archive
`common` installs root-side — the pkexec helper, its PolicyKit policy, and the
GSettings schemas — into every image. `CHAIRLIFT_SCHEMA_REF` is the release the
user-scoped GUI (the Homebrew cask) and `tests/check-chairlift-config` validate
the managed config against. One is baked into the image at build time; the
other ships in the desktop application the user launches, and the two are
maintained separately — Renovate automerges the one-line `CHAIRLIFT_RELEASE`
bump while `CHAIRLIFT_SCHEMA_REF` moves with the cask release (and
`tests/check-chairlift-config` fails if it drifts from
`projectbluefin/homebrew-tap`'s `Casks/chairlift.rb`) — so a GUI/helper version
skew is normal. The two pins are deliberately not tied to each other: forcing
them to the same value would fight that design.

When they differ, keep the image's shipped schemas at or above the
config-validation pin. The schemas the running GUI loads come from
`CHAIRLIFT_RELEASE`; the config it reads is validated against
`CHAIRLIFT_SCHEMA_REF`. ChairLift treats a config key its loaded schemas do not
know as a schema error and disables the whole application, so a shipped schema
older than the config the GUI validates against is the unsafe direction. Bump
them to the same ChairLift release in one change when you can; if they must
drift, bring `CHAIRLIFT_RELEASE` up to at least `CHAIRLIFT_SCHEMA_REF` first so
the loaded schemas still accept the config.

---

## Confirming the service is working — Report a Problem

`ujust report` (the Report a Problem app) shows the failed units that
`systemd-report` returns, which includes `systemctl list-units --state=failed`.
If `brew-preinstall.service` fails for a user, it appears in their report. This
is the primary signal available today.

**What is not captured today:**
- The brew-preinstall state file contents (`~/.local/share/ublue-os/brew-preinstall-state.json`)
- The brew-preinstall journal log (success path, hash, packages installed/removed)
- Whether the service ran successfully vs was skipped (brew not installed)

Capturing these belongs in the report app's opt-in diagnostics
(`projectbluefin/bluefin-report`); common ships no collector of its own.

---

## Merging order for the factory

When adding a package that spans multiple repos, merge in this order:

1. `projectbluefin/common` — add/remove from `preinstall.d/system-cli.Brewfile`
2. `projectbluefin/dakota` — remove the `.bst` element from `elements/bluefin/`
   and its entry from `elements/bluefin/deps.bst`
3. `projectbluefin/utah` — remove any corresponding downstream package if present

The common PR must land first — downstream PRs depend on the service being
present in the image they consume.

---

## Path convention

Keep the real implementation in `/usr/libexec/brew-preinstall` and leave
`/usr/bin/brew-preinstall` as a thin compatibility wrapper. This matches
the bootc/FHS split: internal image helpers in `/usr/libexec`, user-facing
commands in `/usr/bin`, static Brewfiles in `/usr/share`.
