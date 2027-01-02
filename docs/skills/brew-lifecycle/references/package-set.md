# Package Set — brew-lifecycle

Part of [brew-lifecycle](../SKILL.md) — current default package list, what belongs in preinstall.d, the fzf/ujust bootstrap, opt-in Brewfiles, and the shared/ vs bluefin/ placement rule.

---

## Current default package set (preinstall.d)

`system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/system-cli.Brewfile`
defines the default CLI set. Other Brewfiles in the same directory also
provision managed packages for every variant (currently `chairlift.Brewfile`
and `bluefin-report.Brewfile`). The CLI set contains 11 packages:

| Package | Purpose | Deps |
|---|---|---|
| `fzf` | Fuzzy finder | static |
| `glow` | Markdown renderer | static |
| `htop` | Process viewer | `ncurses` |
| `rclone` | Cloud storage sync | static |
| `restic` | Backup tool | static |
| `smartmontools` | Drive SMART monitor | static |
| `squashfs` | Squashfs tools | `lz4, lzo, xz, zstd` |
| `starship` | Shell prompt | static |
| `tcpdump` | Packet analyzer | `libpcap, openssl@4` |
| `tmux` | Terminal multiplexer | `libevent, ncurses, utf8proc` |
| `ykman` | YubiKey management | `cryptography, python@3.14` |

**Removed:** `inxi` (system info, redundant with `fastfetch` on the image) and
`nvtop` (GPU monitor, hardware-specific — not everyone has a GPU).

### Managed casks

Brewfiles in `system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/`
install these casks for every user:

| Brewfile | App | Cask |
|---|---|---|
| `chairlift.Brewfile` | ChairLift | `projectbluefin/tap/chairlift` |
| `bluefin-report.Brewfile` | Report a problem | `projectbluefin/tap/bluefin-report` |

Each uses the same tap/cask shape:

```ruby
tap "projectbluefin/tap", trusted: true
cask "projectbluefin/tap/<cask>"
```

These are OS-managed like the default formula set: add a cask and every user
gets it on next login after update; remove it and users whose state file shows
it as managed have it uninstalled. The `trusted: true` tap flag is required.
Each cask must remain pinned upstream in `projectbluefin/tap`; do not vendor an
unpinned replacement cask into common. ChairLift's cask tracks
`projectbluefin/chairlift` releases.

Both casks install their desktop entry and icons in the installing user's
`~/.local/share`, which — with Homebrew's single shared prefix — means only the
first user ever receives them. `common` therefore also ships the upstream
desktop file and icons system-wide; see
[service-mechanics.md](service-mechanics.md).

### What belongs in preinstall.d

`preinstall.d/` is for packages every user gets automatically, managed
entirely by the OS. The contract is unambiguous:

**Add a line → every user gets it on next login after update.**
**Remove a line → every user who got it through the managed set gets it
uninstalled on next login after update.**

**Belongs here:**
- Universal CLI tools with no hardware prerequisite
- Tools that should be present before the user does anything
- Things with broad utility regardless of workflow (backups, prompt, terminal)
- Static binaries preferred — zero transitive deps is ideal

**Does not belong here:**
- Hardware-specific tools (`nvtop` — not everyone has a GPU)
- Tool-specific workflows (`ykman` — not everyone has a YubiKey, but it stays
  for now as a low-cost dep carrier; revisit if `python@3.14` becomes a problem)
- Anything that is naturally opt-in (`k8s-tools`, `cncf`, `ide`, etc.) — those
  go in the other Brewfiles and are installed through ChairLift's Applications page
- Packages already on the image (`fastfetch`, `gum`, `just`, `gcc`) — no need
  to duplicate them in brew

### `fzf` and `ujust --choose`

`fzf` is managed through `system-cli.Brewfile`, so it may be unavailable before
the first-login `brew-preinstall.service` completes. The `ujust` wrapper
bootstraps `fzf` on demand when `--choose` is requested, then reinitializes the
Homebrew environment before dispatching to `just`. Keep this bootstrap path
separate from ordinary `ujust` commands so missing Homebrew does not affect
non-interactive recipes.

---

## Opt-in Brewfiles (ChairLift)

These live in `system_files/shared/usr/share/ublue-os/homebrew/` (not in
`preinstall.d/`) and are installed when the user selects them in ChairLift's
Applications page:

- `ai-tools.Brewfile`
- `artwork.Brewfile`
- `cli.Brewfile`
- `cncf.Brewfile`
- `experimental-ide.Brewfile`
- `fonts.Brewfile`
- `fonts-dev.Brewfile`
- `ide.Brewfile`
- `k8s-tools.Brewfile`
- `nsl.Brewfile` — NSL development machines (requires host virtualization support)
- `swift.Brewfile`

`artwork.Brewfile` installs `bluefin-wallpapers-extra` from
`projectbluefin/tap`. `brew bundle` matches installed casks by bare token, so
users who already have the `ublue-os/tap/bluefin-wallpapers-extra` cask get a
no-op on re-bundle and keep the old artifact. Opt-in Brewfiles are outside the
`brew-preinstall` migration, so this switch is intentionally not migrated
automatically; to move an existing install to the projectbluefin cask, run:

```bash
brew uninstall --cask ublue-os/tap/bluefin-wallpapers-extra
brew install --cask projectbluefin/tap/bluefin-wallpapers-extra
```

Bluefin-specific (in `system_files/bluefin/`):
- `full-desktop.Brewfile` — Curated modern open-source workstation suite (Flathub + FlatPark)

These are validated by the `validate-brewfiles.yaml` CI workflow on every PR
that touches `system_files/shared/usr/share/ublue-os/homebrew/**` or
`system_files/shared/usr/share/ublue-os/oem/**`; the OEM
`packages.Brewfile`s are validated too.

### ChairLift `brew_bundles_group`

ChairLift's `applications_page.brew_bundles_group` in
`/usr/share/chairlift/config.yml` points `bundles_paths` at
`/usr/share/ublue-os/homebrew` and renders one installable bundle per
**immediate** `*.Brewfile` child, naming the bundle after the filename stem.
So a file added here also appears on ChairLift's Applications page without any
further wiring — and the filename is user-visible UI text.
Two consequences when adding a bundle:

- The file must be a **direct** child of the directory and carry the exact
  `.Brewfile` suffix. ChairLift does not recurse, and a misplaced file is
  silently absent from the UI rather than an error.
- Names must be unique and readable as a bundle label
  (`wallpaper-slideshow`, not `wallpaper_slideshow_v2`).

The bundle only covers **install**. Do not add an uninstall action for a
bundle, and do not invent a group to express one — an unknown group key fails
ChairLift's strict schema validation and disables the whole application.

CI's `scripts/validate-brewfiles.sh` validator skips `flatpak` lines (it only
validates `brew` and `cask` lines), so the unit tests in `test_chairlift_config.py`
are what pin these app ids.

### Auditing Flatpak entries for maintenance

`full-desktop.Brewfile` is a curated recommendation list spanning Flathub
(`flatpak "<app-id>"`) and FlatPark (`flatpak "<app-id>", remote: "flatpark"`).
`brew bundle` installs Flatpaks with `flatpak install -y --system <remote> <app-id>`,
using Bluefin's system-wide `flatpark` remote shipped at
`system_files/shared/usr/share/flatpak/remotes.d/flatpark.flatpakrepo`.
Prune entries that their store or upstream no longer maintains:

1. **Flathub entries (`flatpak "<app-id>"`)**: fetch
   `https://flathub.org/api/v2/appstream/<app-id>`. HTTP 404 means the app is
   delisted; `is_eol: true` means Flathub flags it as end-of-life. Cross-check
   `https://flathub.org/api/v2/eol/message`, a JSON map of app ID to Flathub's
   official EOL reason (the same source `refresh-featured-apps.py` uses).
   Any EOL flag or EOL message is grounds to remove the line. Check packaging
   status via `gh api repos/flathub/<app-id>` (`archived` and recent pushes):
   an archived repo or a 404 often means the app was renamed or delisted.
   Search Flathub (`org:flathub`) for the current ID before deleting:
   `com.clarahobbs.chessclock` moved to `eu.fortysixandtwo.chessclock`, while
   the replacement Cartridges ID `page.kramo.Cartridges` is itself EOL. Replace
   only with a live, non-EOL ID.
2. **FlatPark entries (`flatpak "<app-id>", remote: "flatpark"`)**:
   - Confirm the app ID is listed in `https://flatpark.org/search-index.json`
     (delisted apps disappear from the index) and resolves via
     `flatpak remote-info --system flatpark <app-id>`.
   - Fetch
     `https://raw.githubusercontent.com/flatpark/flatpark/main/registry/<app-id>/flatpark.yml`
     (the same registry source `scripts/refresh-featured-apps.py` uses). Verify
     `policy.proprietary` is `false` for strictly FLOSS curations like
     `full-desktop.Brewfile`, and inspect `source_url` / `website` and
     `build.mode`. `policy.proprietary: false` only means the app is not
     proprietary; it does not prove an open-source license. Also check the
     source repository's license is OSI-approved for the whole app (no
     source-available, open-core or mixed-license terms such as
     `catalog.source_public` pointing at a custom/multi-license LICENSE) and
     reject or prune apps that fail (note that `extra-data` downloads prebuilt upstream binaries
     at install time rather than building from source).
   - Confirm the app ID is not denied in
     `system_files/shared/usr/share/flatpak/flatpark.filter`
     (`deny app/<app-id>/*`), which suppresses FlatPark duplicates of Flathub
     IDs. If an app later lands on Flathub and becomes filtered out of
     FlatPark, switch the entry to Flathub (`flatpak "<app-id>"`) or prune it.
3. **Upstream activity (both remotes)**: resolve the upstream repository from
   Flathub appstream (`urls.vcs_browser` or `homepage`; some `/source` pages
   redirect to GitHub/GitLab) or FlatPark's `flatpark.yml` (`source_url` /
   `website`). Check archived state, latest release, and recent source commits.
   Filter out translation-only, CI, and dependency-bump commits when judging
   code activity — translation commits are not app maintenance. For
   GitLab/GitHub repos, query commits on the source path directly (e.g.
   `commits?path=src`). Slow/dormant upstream is not an EOL signal by itself;
   flag it separately rather than silently keeping it as "maintained".
4. **Verify the result**:
   - Every Flathub entry (`flatpak "<app-id>"`) must return HTTP 200 from
     `https://flathub.org/api/v2/appstream/<app-id>` with `is_eol` false and no
     entry in `/eol/message`.
   - Every entry must build for aarch64 (`arches` in Flathub's summary or
     FlatPark's `flatpark.yml`); x86_64-only entries must sit inside an
     `if Hardware::CPU.intel?` ... `end` block (not a trailing `if` suffix, which
     `scripts/validate-brewfiles.sh` rejects) so ARM machines skip them.
   - Every FlatPark entry (`flatpak "<app-id>", remote: "flatpark"`) must be
     listed in `https://flatpark.org/search-index.json`, have a live
     `registry/<app-id>/flatpark.yml` matching the Brewfile's license policy
     (`policy.proprietary: false` for `full-desktop.Brewfile`), not be denied
     by `system_files/shared/usr/share/flatpak/flatpark.filter`, and resolve
     against the `flatpark` system remote.
   - Every entry must be open source: the source repository's license must be
     OSI-approved for the whole app. Source-available, open-core and
     mixed-license apps fail this audit even if `policy.proprietary` is `false`.
   - Run `brew bundle list --all --file=system_files/bluefin/usr/share/ublue-os/homebrew/full-desktop.Brewfile`
     to confirm every line parses cleanly.

---

## Brewfile scope: shared/ vs bluefin/ for all-variant packages

**Rule:** Any package that should install on ALL variants (dakota, utah) must live in `system_files/shared/preinstall.d/`, not `system_files/bluefin/preinstall.d/`.

`system_files/bluefin/` is included by GNOME desktop variants (Utah, and Dakota via its `common.bst` element). However, placing an all-variant package there creates ambiguity about whether non-desktop variants get it.

**Resolution:** `shared/preinstall.d/` is the unambiguous home for any package that is factory-wide. `bluefin/preinstall.d/` should only contain packages that are intentionally absent from Dakota.

**Concrete example:** `chairlift.Brewfile` lives in
`system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/`, making its
all-variant provisioning explicit.
