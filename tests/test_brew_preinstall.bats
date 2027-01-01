#!/usr/bin/env bats
# Tests for system_files/shared/usr/libexec/brew-preinstall,
# its /usr/bin wrapper, and its systemd user unit.
#
# Strategy: patch the hardcoded absolute paths in the libexec script to
# temp-dir equivalents so tests run without root or real Homebrew.
# The mock brew's shellenv subcommand adds the mock bin dir to PATH so
# subsequent `brew` calls (bundle, list, uninstall) all hit the mock.
# HOME is overridden so STATE_FILE lands in a writable temp dir.
#
# Run: bats tests/test_brew_preinstall.bats

bats_require_minimum_version 1.5.0

BREW_PREINSTALL="$BATS_TEST_DIRNAME/../system_files/shared/usr/libexec/brew-preinstall"
BREW_PREINSTALL_WRAPPER="$BATS_TEST_DIRNAME/../system_files/shared/usr/bin/brew-preinstall"
BREW_PREINSTALL_SERVICE="$BATS_TEST_DIRNAME/../system_files/shared/usr/lib/systemd/user/brew-preinstall.service"
BREW_PREINSTALL_PRESET="$BATS_TEST_DIRNAME/../system_files/shared/usr/lib/systemd/user-preset/01-brew-preinstall.preset"
UBLUE_USER_SETUP_SERVICE="$BATS_TEST_DIRNAME/../system_files/shared/usr/lib/systemd/user/ublue-user-setup.service"
WORKDIR=""
PATCHED_SCRIPT=""
PATCHED_WRAPPER=""

setup() {
    WORKDIR="$(mktemp -d /var/tmp/bluefin-common-brew-preinstall.XXXXXX)"
    export WORKDIR

    mkdir -p "${WORKDIR}/bin" "${WORKDIR}/preinstall.d"

    # Override HOME so STATE_FILE lands in a writable location
    export HOME="${WORKDIR}"
    # A neutral account name, so the GDM-session guard never fires by accident.
    export USER="bluefin-test"

    # Brew mock: shellenv adds our mock bin dir to PATH so `brew bundle` etc.
    # all hit this stub and not any real brew on the system.
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv)
        printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin"
        ;;
    bundle)
        ;;
    list)
        exit 0
        ;;
    uninstall)
        ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    # Patch hardcoded paths in the script to temp-dir equivalents
    PATCHED_SCRIPT="${WORKDIR}/brew-preinstall"
    sed \
        -e "s|/home/linuxbrew/.linuxbrew/bin/brew|${WORKDIR}/bin/brew|g" \
        -e "s|/usr/share/ublue-os/homebrew/preinstall.d|${WORKDIR}/preinstall.d|g" \
        "${BREW_PREINSTALL}" > "${PATCHED_SCRIPT}"
    chmod +x "${PATCHED_SCRIPT}"

    PATCHED_WRAPPER="${WORKDIR}/brew-preinstall-wrapper"
    sed \
        -e "s|/usr/libexec/brew-preinstall|${PATCHED_SCRIPT}|g" \
        "${BREW_PREINSTALL_WRAPPER}" > "${PATCHED_WRAPPER}"
    chmod +x "${PATCHED_WRAPPER}"
}

mock_brew_lists() {
    local formulas="$1"
    local casks="$2"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle) ;;
    list)
        case "\$2" in
            --formula) printf '%s\n' "${formulas}" ;;
            --cask) printf '%s\n' "${casks}" ;;
        esac
        ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"
}

teardown() {
    rm -rf "${WORKDIR}"
}

# ---------------------------------------------------------------------------
# Systemd integration
# ---------------------------------------------------------------------------

@test "brew-preinstall service: runs after the graphical session with reduced resource priority" {
    grep -Fxq \
        "After=ublue-user-setup.service graphical-session.target" \
        "${BREW_PREINSTALL_SERVICE}"
    grep -Fxq "Slice=background.slice" "${BREW_PREINSTALL_SERVICE}"
    grep -Fxq "IOWeight=10" "${BREW_PREINSTALL_SERVICE}"
    local unit_section service_section
    unit_section="$(sed -n '/^\[Unit\]$/,/^\[Service\]$/p' "${BREW_PREINSTALL_SERVICE}")"
    service_section="$(sed -n '/^\[Service\]$/,/^\[Install\]$/p' "${BREW_PREINSTALL_SERVICE}")"
    [[ "${unit_section}" == *"StartLimitBurst=3"* ]]
    [[ "${service_section}" != *"StartLimitBurst="* ]]
    grep -Fxq "WantedBy=graphical-session.target" "${BREW_PREINSTALL_SERVICE}"
    ! grep -q "network-online.target" "${BREW_PREINSTALL_SERVICE}"
    ! grep -q "network-online.target" "${UBLUE_USER_SETUP_SERVICE}"
}

@test "brew-preinstall service: preset delivery and systemd transaction preserve ordering" {
    local unit_dir="${WORKDIR}/systemd-user"
    mkdir -p "${unit_dir}/graphical-session.target.wants"
    # Verify with a standalone system-manager transaction because CI has no
    # user manager. Target/Wants/After ordering semantics are identical.
    sed 's|ExecStart=/usr/bin/brew-preinstall|ExecStart=/bin/true|' \
        "${BREW_PREINSTALL_SERVICE}" > "${unit_dir}/brew-preinstall.service"
    sed 's|ExecStart=/usr/bin/ublue-user-setup|ExecStart=/bin/true|' \
        "${UBLUE_USER_SETUP_SERVICE}" > "${unit_dir}/ublue-user-setup.service"
    ln -s ../brew-preinstall.service \
        "${unit_dir}/graphical-session.target.wants/brew-preinstall.service"

    cat > "${unit_dir}/graphical-session.target" <<'EOF'
[Unit]
Description=Test graphical session
StopWhenUnneeded=yes
EOF

    grep -Fxq "enable brew-preinstall.service" "${BREW_PREINSTALL_PRESET}"

    run env \
        SYSTEMD_LOG_LEVEL=debug \
        SYSTEMD_UNIT_PATH="${unit_dir}:/usr/lib/systemd/system" \
        systemd-analyze verify \
        graphical-session.target \
        brew-preinstall.service \
        ublue-user-setup.service
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Before: brew-preinstall.service"* ]]
    [[ "${output}" == *"After: graphical-session.target"* ]]
    [[ "${output}" != *"ordering cycle"* ]]
    [[ "${output}" != *"Unit network-online.target not found"* ]]
}

# ---------------------------------------------------------------------------
# Wrapper
# ---------------------------------------------------------------------------

@test "brew-preinstall wrapper: delegates to libexec implementation" {
    run bash "${PATCHED_WRAPPER}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"no Brewfiles"* ]]
}

# ---------------------------------------------------------------------------
# Opt-in ChairLift lifecycle handoff
# ---------------------------------------------------------------------------

@test "brew-preinstall: ChairLift still installs normally without handoff" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_WRAPPER}"
    [ "${status}" -eq 0 ]
    grep -Fxq 'brew tap frostyard/tap' "${WORKDIR}/brew.log"
    grep -Fxq "brew bundle --file=${WORKDIR}/preinstall.d/chairlift.Brewfile" "${WORKDIR}/brew.log"
    jq -e '.casks == ["chairlift"]' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: external ChairLift skips its tap bundle hash and removal only" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    printf 'brew "jq"\n' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"old","packages":["jq"],"casks":["chairlift","frostyard/tap/chairlift","ublue-os/tap/chairlift","other"]}\n' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_WRAPPER}" --external-chairlift
    [ "${status}" -eq 0 ]
    ! grep -q 'chairlift\|frostyard/tap' "${WORKDIR}/brew.log"
    grep -Fxq "brew bundle --file=${WORKDIR}/preinstall.d/system-cli.Brewfile" "${WORKDIR}/brew.log"
    grep -Fxq 'brew uninstall --cask other' "${WORKDIR}/brew.log"
    expected_hash="$(sha256sum "${WORKDIR}/preinstall.d/system-cli.Brewfile" | cut -d' ' -f1)"
    jq -e --arg hash "${expected_hash}" '.hash == $hash and .packages == ["jq"] and .casks == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    # Changes to the externally owned declaration must not trigger bundle.
    printf '# external installer update\n' >> "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_WRAPPER}" --external-chairlift
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to do"* ]]
    ! grep -q 'brew bundle' "${WORKDIR}/second.log"
}

@test "brew-preinstall: external ChairLift remains protected when its Brewfile is gone" {
    printf 'brew "jq"\n' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"old","packages":[],"casks":["chairlift"]}\n' > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}" --external-chairlift
    [ "${status}" -eq 0 ]
    ! grep -q 'brew uninstall' "${WORKDIR}/brew.log"
}

@test "brew-preinstall: no handoff still removes ChairLift dropped from the managed set" {
    printf 'brew "jq"\n' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"old","packages":[],"casks":["chairlift"]}\n' > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -Fxq 'brew uninstall --cask chairlift' "${WORKDIR}/brew.log"
}

@test "brew-preinstall: only externally owned ChairLift is a no-op" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}" --external-chairlift
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: capability probe works without Homebrew and touches no state" {
    rm "${WORKDIR}/bin/brew"
    run bash "${PATCHED_WRAPPER}" --capabilities
    [ "${status}" -eq 0 ]
    [ "${output}" = external-chairlift-v1 ]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: unknown option fails before any Brew operation" {
    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}" --external-chairlif
    [ "${status}" -eq 2 ]
    [ ! -e "${WORKDIR}/brew.log" ]
}

# ---------------------------------------------------------------------------
# Early-exit guards
# ---------------------------------------------------------------------------

@test "brew-preinstall: exits 0 with message when brew is not found" {
    rm -f "${WORKDIR}/bin/brew"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"brew not found"* ]]
}

@test "brew-preinstall: exits 0 with message when preinstall.d does not exist" {
    rm -rf "${WORKDIR}/preinstall.d"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"no preinstall.d"* ]]
}

@test "brew-preinstall: exits 0 with message when preinstall.d contains no Brewfiles" {
    # directory exists but is empty

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"no Brewfiles"* ]]
}

@test "brew-preinstall: GDM greeter and initial-setup sessions skip before any brew call" {
    printf 'tap "projectbluefin/tap"\nbrew "ripgrep"\n' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    local user
    for user in gdm gdm-greeter gdm-greeter-2 gdm-initial-setup; do
        USER="${user}" BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
        [ "${status}" -eq 0 ]
        [[ "${output}" == *"GDM session (${user}), skipping"* ]]
    done

    # A transient account is also recognised by its GDM-owned home.
    USER="transient" HOME="/run/gdm/home/transient" BREW_LOG="${WORKDIR}/brew.log" \
        run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"GDM session (transient), skipping"* ]]

    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: a user who does not own the Homebrew prefix skips before any brew call" {
    # Point the ownership check at a directory the test user cannot own.
    [[ "${EUID}" -ne 0 ]] || skip "root owns /, so the non-owner case cannot be built"
    sed -i 's|^brew_prefix=.*|brew_prefix=/|' "${PATCHED_SCRIPT}"
    grep -Fxq 'brew_prefix=/' "${PATCHED_SCRIPT}"
    printf 'tap "projectbluefin/tap"\nbrew "ripgrep"\n' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"/ belongs to "*", not bluefin-test, skipping"* ]]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: the owner of the Homebrew prefix runs" {
    # setup() puts the mock prefix in WORKDIR, which the test user owns.
    [ -O "${WORKDIR}" ]
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"belongs to"* ]]
    grep -q "brew bundle" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: a real user whose name starts with gdm still runs" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    USER="gdmfan" BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"GDM session"* ]]
    grep -q "brew bundle" "${WORKDIR}/brew.log"
}

# ---------------------------------------------------------------------------
# Hash-unchanged fast path
# ---------------------------------------------------------------------------

@test "brew-preinstall: fast-exits when Brewfile hash is unchanged" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    expected_hash="$(cat "${WORKDIR}/preinstall.d/system-cli.Brewfile" | sha256sum | cut -d' ' -f1)"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":["ripgrep"]}' "${expected_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to do"* ]]
    ! grep -q "brew bundle" "${WORKDIR}/brew.log" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Hash-changed: install path
# ---------------------------------------------------------------------------

@test "brew-preinstall: runs brew bundle when Brewfiles have changed" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Brewfiles changed"* ]]
    grep -q "brew bundle" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: passes --file to brew bundle" {
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/tools.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "\-\-file=" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: runs brew bundle for each Brewfile" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/a.Brewfile"
    echo 'brew "fd"'      > "${WORKDIR}/preinstall.d/b.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    bundle_count="$(grep -c "brew bundle" "${WORKDIR}/brew.log" || true)"
    [ "${bundle_count}" -eq 2 ]
}

# ---------------------------------------------------------------------------
# Ownership — declarations already installed before bundle remain user-owned
# ---------------------------------------------------------------------------

@test "brew-preinstall: does not adopt a user-owned formula or remove it later" {
    echo 'brew "htop"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mock_brew_lists "htop" ""

    BREW_LOG="${WORKDIR}/first.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.packages == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q '^brew uninstall htop ' "${WORKDIR}/second.log"
    jq -e '.packages == ["ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: manages a formula installed by the bundle and removes it later" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.packages == ["ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    echo 'brew "htop"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q '^brew uninstall ripgrep --ignore-dependencies$' \
        "${WORKDIR}/second.log"
    jq -e '.packages == ["htop"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: preserves a previously managed formula across reconciliation" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]

    echo 'brew "fd"' >> "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mock_brew_lists "ripgrep" ""
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q '^brew uninstall ripgrep ' "${WORKDIR}/second.log"
    jq -e '.packages == ["fd", "ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: preserves legacy managed formula state" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"]}\n' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    mock_brew_lists "ripgrep" ""

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.packages == ["ripgrep"] and .casks == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

# ---------------------------------------------------------------------------
# Package removal — packages dropped from Brewfile are uninstalled
# ---------------------------------------------------------------------------

@test "brew-preinstall: uninstalls package removed from managed set" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    # Simulate old state that also had fd (now dropped)
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["fd","ripgrep"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew uninstall" "${WORKDIR}/brew.log"
    grep -q "fd" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: repository manifests remove previously managed bluefinctl" {
    cp "${BATS_TEST_DIRNAME}/../system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/"*.Brewfile \
        "${WORKDIR}/preinstall.d/"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["bluefinctl"],"casks":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q '^brew uninstall bluefinctl --ignore-dependencies$' "${WORKDIR}/brew.log"
    run ! grep -q 'bluefinctl' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    run ! grep -q '^brew tap .*bluefinctl' "${WORKDIR}/brew.log"
}

@test "brew-preinstall: repository manifests leave untracked installs alone" {
    cp "${BATS_TEST_DIRNAME}/../system_files/shared/usr/share/ublue-os/homebrew/preinstall.d/"*.Brewfile \
        "${WORKDIR}/preinstall.d/"

    # Override brew mock: ChairLift is not installed on this fresh machine,
    # so the named cask query must fail. With the permissive default mock
    # the rebrand migration gate would read "installed" and "migrate" a
    # cask that is not there.
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   ;;
    trust|untap) ;;
    list)
        if [[ "\$2" == "--cask" && -n "\$3" ]]; then
            exit 1
        fi
        exit 0
        ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    run ! grep -q '^brew uninstall ' "${WORKDIR}/brew.log"
    run ! grep -q 'bluefinctl' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: does not uninstall package still in Brewfile" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall" "${WORKDIR}/brew.log" 2>/dev/null
}

@test "brew-preinstall: skips uninstall for package not installed by brew" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["fd","ripgrep"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    # Override brew mock: list returns 1 (not installed)
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   ;;
    list)
        if [[ "\$2" == "--formula" && -n "\$3" ]]; then
            exit 1
        fi
        exit 0
        ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall" "${WORKDIR}/brew.log" 2>/dev/null
}

# ---------------------------------------------------------------------------
# State file — written atomically via tmp + mv
# ---------------------------------------------------------------------------

@test "brew-preinstall: writes state file after successful run" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: state file contains hash and package list after run" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]

    state_file="${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    [ -f "${state_file}" ]
    stored_hash="$(jq -r '.hash' "${state_file}")"
    [ -n "${stored_hash}" ]
    pkgs="$(jq -r '.packages[]' "${state_file}")"
    [[ "${pkgs}" == *"ripgrep"* ]]
}

@test "brew-preinstall: does not leave a .tmp state file after run" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json.tmp" ]
}

@test "brew-preinstall: re-runs after Brewfile changes (hash mismatch)" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    # First run — sets state
    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"complete"* ]]

    # Change Brewfile — hash changes
    echo 'brew "fd"' >> "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    BREW_LOG="${WORKDIR}/brew2.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"Brewfiles changed"* ]]
    grep -q "brew bundle" "${WORKDIR}/brew2.log"
}

# ---------------------------------------------------------------------------
# Cask lifecycle
# ---------------------------------------------------------------------------

@test "brew-preinstall: handles cask-only Brewfile without aborting" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"complete"* ]]
}

@test "brew-preinstall: tracks casks in state file" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]

    state_file="${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    [ -f "${state_file}" ]
    casks="$(jq -r '.casks[]' "${state_file}")"
    [[ "${casks}" == *"chairlift"* ]]
}

@test "brew-preinstall: uninstalls cask removed from managed set" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"],"casks":["chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    grep -q "chairlift" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: does not uninstall cask still in Brewfile" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":[],"casks":["chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log" 2>/dev/null
}

@test "brew-preinstall: skips uninstall for cask not installed by brew" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"],"casks":["chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    # Override brew mock: list --cask returns 1 (not installed)
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   ;;
    list)
        if [[ "\$2" == "--cask" && -n "\$3" ]]; then
            exit 1
        fi
        exit 0
        ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log" 2>/dev/null
}

@test "brew-preinstall: handles legacy state file without casks key" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"complete"* ]]
}

@test "brew-preinstall: handles mixed brew and cask Brewfiles" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/formulas.Brewfile"
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/casks.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"complete"* ]]

    state_file="${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    pkgs="$(jq -r '.packages[]' "${state_file}")"
    [[ "${pkgs}" == *"ripgrep"* ]]
    casks="$(jq -r '.casks[]' "${state_file}")"
    [[ "${casks}" == *"chairlift"* ]]
}

@test "brew-preinstall: does not adopt a user-owned cask or remove it later" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    mock_brew_lists "" "chairlift"

    BREW_LOG="${WORKDIR}/first.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.casks == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    echo 'cask "zed"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q '^brew uninstall --cask chairlift$' "${WORKDIR}/second.log"
    jq -e '.casks == ["zed"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: manages a cask installed by the bundle and removes it later" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.casks == ["chairlift"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    echo 'cask "zed"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q '^brew uninstall --cask chairlift$' "${WORKDIR}/second.log"
    jq -e '.casks == ["zed"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: preserves a previously managed cask across reconciliation" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]

    echo 'cask "zed"' >> "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    mock_brew_lists "" "chairlift"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q '^brew uninstall --cask chairlift$' "${WORKDIR}/second.log"
    jq -e '.casks == ["chairlift", "zed"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: accepts indented single-quoted cask declarations" {
    echo "  cask 'chairlift'" > "${WORKDIR}/preinstall.d/apps.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":[],"casks":["chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "uninstall --cask chairlift" "${WORKDIR}/brew.log" 2>/dev/null
    jq -e '.casks == ["chairlift"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: accepts indented single-quoted formula declarations" {
    echo "  brew 'ripgrep'" > "${WORKDIR}/preinstall.d/tools.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"],"casks":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "uninstall ripgrep" "${WORKDIR}/brew.log" 2>/dev/null
    jq -e '.packages == ["ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: renaming a cask from tap-qualified to bare does not uninstall it" {
    echo 'cask "chairlift"' > "${WORKDIR}/preinstall.d/apps.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":[],"casks":["frostyard/tap/chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"removing cask frostyard/tap/chairlift"* ]]
    ! grep -q "uninstall --cask" "${WORKDIR}/brew.log" 2>/dev/null
    jq -e '.casks == ["chairlift"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: renaming a formula from tap-qualified to bare does not uninstall it" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/tools.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["homebrew/core/ripgrep"],"casks":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"removing homebrew/core/ripgrep"* ]]
    ! grep -q "uninstall homebrew/core/ripgrep" "${WORKDIR}/brew.log" 2>/dev/null
    jq -e '.packages == ["ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: cask removal does not touch formula with same diff" {
    echo 'brew "chairlift-formula"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["chairlift-formula"],"casks":["chairlift"]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "uninstall --cask chairlift" "${WORKDIR}/brew.log"
    ! grep -q "uninstall chairlift-formula" "${WORKDIR}/brew.log" 2>/dev/null
}

@test "brew-preinstall: state file has empty casks array when no cask lines" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]

    state_file="${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    [ "$(jq '.casks | length' "${state_file}")" -eq 0 ]
}

@test "brew-preinstall: one failing Brewfile does not block the others" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/a-fail.Brewfile"
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/b-ok.Brewfile"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)
        if [[ "\$*" == *"a-fail"* ]]; then
            exit 1
        fi
        ;;
    list)     exit 0 ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    grep -q "b-ok.Brewfile" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"will retry"* ]]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
    ! grep -q "uninstall" "${WORKDIR}/brew.log" 2>/dev/null
}

@test "brew-preinstall: bundle failure skips removals entirely" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["fd","ripgrep"],"casks":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   exit 1 ;;
    list)     exit 0 ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    ! grep -q "uninstall" "${WORKDIR}/brew.log" 2>/dev/null
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "oldhash" ]
}

@test "brew-preinstall: corrupt state file warns, skips removals, rebuilds state" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    echo 'not json at all {{' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"state file is corrupt"* ]]
    ! grep -q "uninstall" "${WORKDIR}/brew.log" 2>/dev/null
    jq -e . "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" >/dev/null
}

@test "brew-preinstall: failed uninstall keeps old state so removal is retried" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["fd","ripgrep"],"casks":[]}' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   ;;
    list)     exit 0 ;;
    uninstall)
        echo "mock uninstall failure" >&2
        exit 1
        ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"removals failed"* ]]
    [[ "${output}" == *"mock uninstall failure"* ]]
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "oldhash" ]
    pkgs="$(jq -r '.packages[]' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [[ "${pkgs}" == *"fd"* ]]
}

@test "brew-preinstall: failed cask uninstall keeps old state so removal is retried" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["ripgrep"],"casks":["oldapp"]}\n' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    sed -i '2i [[ "$*" == "uninstall --cask oldapp" ]] && exit 1' "${WORKDIR}/bin/brew"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not remove cask oldapp"* ]]
    run jq -r '.hash, .casks[]' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    [ "${output}" = $'oldhash\noldapp' ]
}

# The test below fails both inventory queries, so the cask one alone would
# satisfy it. An empty formula list on its own would make ripgrep, which the
# user installed, look managed and removable by a later OS update.
@test "brew-preinstall: failed formula snapshot alone does not adopt user-owned formulae" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    sed -i '2i [[ "$*" == "list --formula" ]] && exit 1' "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not snapshot installed formulae"* ]]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-pending.json" ]
    run grep "^brew bundle" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: failed trust aborts before bundling and leaves state unstamped" {
    printf 'tap "projectbluefin/tap"\ncask "chairlift"\n' \
        > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    sed -i '2i [[ "$1" == trust ]] && exit 1' "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"trusting projectbluefin/tap failed"* ]]
    [ ! -e "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
    run grep "^brew bundle" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: inventory failure aborts before bundle and state write" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"oldhash","packages":["fd"],"casks":[]}\n' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    list) exit 1 ;;
    bundle) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not snapshot installed formulae"* ]]
    ! grep -q '^brew bundle ' "${WORKDIR}/brew.log"
    jq -e '.hash == "oldhash" and .packages == ["fd"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

# Mock whose formula inventory is read from a file the bundle pass appends to,
# and whose bundle of a named Brewfile fails while a marker file exists. Models
# a partial bundle failure: the successful Brewfile still installs its package.
mock_brew_partial_bundle() {
    local failing="$1"

    : > "${WORKDIR}/installed-formulas"
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)
        if [[ "\$*" == *"${failing}"* && -f "${WORKDIR}/bundle-fails" ]]; then
            exit 1
        fi
        brewfile="\${2#--file=}"
        sed -nE 's/^[[:space:]]*brew[[:space:]]+"([^"]+)".*/\1/p' "\${brewfile}" \
            >> "${WORKDIR}/installed-formulas"
        sort -u -o "${WORKDIR}/installed-formulas" "${WORKDIR}/installed-formulas"
        ;;
    list)
        case "\$2" in
            --formula) cat "${WORKDIR}/installed-formulas" ;;
            --cask) ;;
        esac
        ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"
}

@test "brew-preinstall: retry after partial bundle failure still manages bundle-installed packages" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/a-ok.Brewfile"
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/b-fail.Brewfile"
    mock_brew_partial_bundle "b-fail"
    touch "${WORKDIR}/bundle-fails"

    BREW_LOG="${WORKDIR}/first.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
    grep -qx "ripgrep" "${WORKDIR}/installed-formulas"

    rm -f "${WORKDIR}/bundle-fails"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.packages == ["fd","ripgrep"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    # The now-managed package is removable once its declaration disappears.
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/a-ok.Brewfile"
    BREW_LOG="${WORKDIR}/third.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q '^brew uninstall ripgrep --ignore-dependencies$' "${WORKDIR}/third.log"
}

@test "brew-preinstall: retry after partial bundle failure keeps user-owned packages user-owned" {
    echo 'brew "htop"' > "${WORKDIR}/preinstall.d/a-ok.Brewfile"
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/b-fail.Brewfile"
    mock_brew_partial_bundle "b-fail"
    printf 'htop\n' > "${WORKDIR}/installed-formulas"
    touch "${WORKDIR}/bundle-fails"

    BREW_LOG="${WORKDIR}/first.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]

    rm -f "${WORKDIR}/bundle-fails"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    jq -e '.packages == ["fd"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"

    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/a-ok.Brewfile"
    BREW_LOG="${WORKDIR}/third.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q '^brew uninstall htop ' "${WORKDIR}/third.log"
}

@test "brew-preinstall: pending inventory is written during a run and cleared on success" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/a-ok.Brewfile"
    echo 'brew "fd"' > "${WORKDIR}/preinstall.d/b-fail.Brewfile"
    mock_brew_partial_bundle "b-fail"
    printf 'htop\n' > "${WORKDIR}/installed-formulas"
    touch "${WORKDIR}/bundle-fails"

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    jq -e '.packages == ["htop"] and .casks == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-pending.json"

    rm -f "${WORKDIR}/bundle-fails"
    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"reusing pre-bundle inventory"* ]]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-pending.json" ]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-pending.json.tmp" ]
}

@test "brew-preinstall: pending inventory from a different hash is not reused" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"staleh","packages":[],"casks":[]}\n' \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-pending.json"
    mock_brew_lists "ripgrep" ""

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"reusing pre-bundle inventory"* ]]
    jq -e '.packages == []' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: taps all Brewfile taps before any bundle runs" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' \
        > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "^brew tap frostyard/tap$" "${WORKDIR}/brew.log"
    first_bundle=$(grep -n "^brew bundle" "${WORKDIR}/brew.log" | head -1 | cut -d: -f1)
    tap_line=$(grep -n "^brew tap frostyard/tap$" "${WORKDIR}/brew.log" | head -1 | cut -d: -f1)
    [ "${tap_line}" -lt "${first_bundle}" ]
}

@test "brew-preinstall: skipped cask marks the run failed so it retries" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' \
        > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   echo "Skipping cask chairlift (requires macOS)" ;;
    list)     exit 0 ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"skipped a cask"* ]]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: failed tap aborts before bundling and leaves state unstamped" {
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' \
        > "${WORKDIR}/preinstall.d/chairlift.Brewfile"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    tap)      exit 1 ;;
    list)     exit 0 ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"will retry"* ]]
    ! grep -q "^brew bundle" "${WORKDIR}/brew.log"
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: bundle output surfaces in the run output" {
    echo 'brew "ripgrep"' > "${WORKDIR}/preinstall.d/system-cli.Brewfile"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
case "\$1" in
    shellenv) printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin" ;;
    bundle)   echo "BUNDLE-OUTPUT-MARKER" ;;
    list)     exit 0 ;;
    uninstall) ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"BUNDLE-OUTPUT-MARKER"* ]]
}


# Models the real dual-tap machine this migration must survive: both
# frostyard/tap and ublue-os/tap provide the bare "chairlift" token, so
# `brew info --cask chairlift` and `brew list --cask chairlift` raise
# TapCaskAmbiguityError (exit 1) just as Homebrew 6.0.21 does. Only
# `info --json=v2 --installed` and fully-qualified tokens answer here.
# The installed cask is stateful: uninstall removes it, a successful bundle of
# chairlift.Brewfile installs the rebranded one, install restores the legacy.
#
# $1 installed tap: a tap name, "unknown" (installed caskfile records no tap)
#    or "none" (ChairLift not installed)
# $2 installed version  $3 version the new tap ships
# $4 space-separated tapped taps
# $5 exit code for `brew uninstall`
# $6 exit code for `brew bundle` of chairlift.Brewfile (0 default)
# $7 exit code for `brew install --cask` (the legacy rollback reinstall)
# $8 exit code for `brew bundle` of any other Brewfile (0 default)
write_chairlift_brew_mock() {
    local installed_tap="$1" installed_version="$2" tapped_version="$3"
    local taps="$4" uninstall_rc="${5:-0}" bundle_rc="${6:-0}"
    local install_rc="${7:-0}" other_bundle_rc="${8:-0}"
    printf '%s %s\n' "${installed_tap}" "${installed_version}" > "${WORKDIR}/chairlift.installed"
    rm -rf "${WORKDIR}/Caskroom/chairlift"
    [[ "${installed_tap}" == none ]] || mkdir -p "${WORKDIR}/Caskroom/chairlift"

    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
BREW_LOG="\${BREW_LOG:-/dev/null}"
printf 'brew %s\n' "\$*" >> "\${BREW_LOG}"
read -r installed_tap installed_version < '${WORKDIR}/chairlift.installed'
# Keep the Caskroom entry the script's cheap pre-check reads in step with
# whatever this invocation leaves installed.
sync_caskroom() {
    local tap _
    read -r tap _ < '${WORKDIR}/chairlift.installed'
    if [[ "\${tap}" == none ]]; then
        rm -rf '${WORKDIR}/Caskroom/chairlift'
    else
        mkdir -p '${WORKDIR}/Caskroom/chairlift'
    fi
}
trap sync_caskroom EXIT
tapped_version='${tapped_version}'
taps='${taps}'
ambiguous=0
[[ " \${taps} " == *" frostyard/tap "* && " \${taps} " == *" ublue-os/tap "* ]] && ambiguous=1
case "\$1" in
    shellenv)
        printf 'export HOMEBREW_PREFIX="%s"\n' "${WORKDIR}"
        printf 'export PATH="%s:\${PATH}"\n' "${WORKDIR}/bin"
        ;;
    tap)
        if [[ \$# -eq 1 ]]; then
            printf '%s\n' \${taps}
        fi
        ;;
    trust|untap) exit 0 ;;
    info)
        if [[ "\$*" == *"--json=v2 --installed"* ]]; then
            [[ -e '${WORKDIR}/installed-info.fail' ]] && exit 1
            if [[ "\${installed_tap}" == none ]]; then
                echo '{"formulae":[],"casks":[]}'
            elif [[ "\${installed_tap}" == unknown ]]; then
                printf '{"formulae":[],"casks":[{"token":"chairlift","tap":null,"installed":"%s"}]}\n' \\
                    "\${installed_version}"
            else
                printf '{"formulae":[],"casks":[{"token":"chairlift","tap":"%s","installed":"%s"}]}\n' \\
                    "\${installed_tap}" "\${installed_version}"
            fi
            exit 0
        fi
        if [[ "\$*" == *"projectbluefin/tap/chairlift"* ]]; then
            printf '{"casks":[{"token":"chairlift","tap":"projectbluefin/tap","version":"%s"}]}\n' \\
                "\${tapped_version}"
            exit 0
        fi
        echo 'Error: Cask chairlift exists in multiple taps.' >&2
        exit 1
        ;;
    list)
        # Real Homebrew: bare inventory queries succeed even when empty, but
        # a named query resolves the bare token first, so it errors when the
        # token is ambiguous or the cask is absent.
        if [[ "\${2:-}" == "--cask" && -n "\${3:-}" ]]; then
            if [[ "\${ambiguous}" -eq 1 ]]; then
                echo 'Error: Cask chairlift exists in multiple taps.' >&2
                exit 1
            fi
            [[ "\${installed_tap}" == none ]] && exit 1
            [[ "\$*" == *"--versions"* ]] && printf 'chairlift %s\n' "\${installed_version}"
        fi
        exit 0
        ;;
    uninstall)
        [[ ${uninstall_rc} -eq 0 ]] && echo 'none -' > '${WORKDIR}/chairlift.installed'
        exit ${uninstall_rc}
        ;;
    install)
        [[ ${install_rc} -eq 0 ]] && echo 'frostyard/tap 0.10.1' > '${WORKDIR}/chairlift.installed'
        exit ${install_rc}
        ;;
    bundle)
        if [[ "\$*" == *chairlift.Brewfile* ]]; then
            [[ ${bundle_rc} -eq 0 ]] && printf 'projectbluefin/tap %s\n' "\${tapped_version}" \\
                > '${WORKDIR}/chairlift.installed'
            exit ${bundle_rc}
        fi
        exit ${other_bundle_rc}
        ;;
esac
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"
}

write_rebranded_chairlift_brewfile() {
    cat > "${WORKDIR}/preinstall.d/chairlift.Brewfile" << 'BREWFILE'
tap "projectbluefin/tap", trusted: true
cask "projectbluefin/tap/chairlift"
BREWFILE
}

@test "brew-preinstall: uninstalls legacy frostyard/tap/chairlift before bundling new cask" {
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew uninstall --cask frostyard/tap/chairlift" "${WORKDIR}/brew.log"
    grep -q "brew untap frostyard/tap" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: migrates ublue-os/tap/chairlift without untapping ublue-os/tap" {
    # Same version on both taps: the installed tap, not the version, decides.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -Fxq "brew uninstall --cask ublue-os/tap/chairlift" "${WORKDIR}/brew.log"
    ! grep -q "brew untap" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: migrates even when the bare chairlift token is ambiguous" {
    # The regression this guards: both taps provide "chairlift", so the old
    # bare-token `brew info --cask chairlift` probe errors out. Swallowing
    # that error skipped the migration, brew bundle saw the token installed,
    # the run stamped its hash and never retried — stranding the user on the
    # pre-rebrand build. An unreadable tap must migrate, not skip.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock unknown 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew uninstall --cask frostyard/tap/chairlift" "${WORKDIR}/brew.log"
    [[ "${output}" == *"installed tap: unknown"* ]]
}

@test "brew-preinstall: unreadable tap on an already-current chairlift is left alone" {
    # Same unreadable installed caskfile, but the installed build already
    # matches what the new tap ships: nothing legacy to migrate, so no
    # pointless uninstall/reinstall churn on every Brewfile change.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock unknown 0.12.2 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: migrates a stranded chairlift after its legacy tap is gone" {
    # The legacy tap can be untapped while its cask stays installed; the
    # bare token is then unambiguous and is the only name left to uninstall.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock unknown 0.10.1 0.12.2 "projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -Fxq "brew uninstall --cask chairlift" "${WORKDIR}/brew.log"
    ! grep -q "brew untap" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: leaves a merely-resolvable legacy chairlift installed elsewhere alone" {
    # frostyard/tap is still tapped, so the bare token resolves to its frozen
    # cask — but ChairLift is not installed. Nothing to migrate.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock none "" 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    ! grep -q "brew untap frostyard/tap" "${WORKDIR}/brew.log"
    [ -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: leaves an installed non-legacy chairlift alone" {
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock projectbluefin/tap 0.12.2 0.12.2 "ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: a Brewfile still on the legacy bare cask never migrates" {
    # Images that have not adopted the rebranded cask keep the old lifecycle:
    # their bare "chairlift" is the cask they want installed.
    printf 'tap "frostyard/tap", trusted: true\ncask "chairlift"\n' \
        > "${WORKDIR}/preinstall.d/chairlift.Brewfile"
    write_chairlift_brew_mock unknown 0.10.1 "" "frostyard/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    ! grep -q "brew untap" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: legacy chairlift migration failure keeps state unstamped and fails" {
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap" 1

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"failed to uninstall legacy frostyard/tap/chairlift"* ]]
    [ ! -f "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json" ]
}

@test "brew-preinstall: migrates a stranded legacy chairlift even when Brewfiles unchanged" {
    # Regression: a machine that previously stamped the hash stays on the
    # legacy cask forever — the content-addressed early-exit prevented the
    # migration gate from ever running. The migration must succeed, brew
    # bundle must run to install the rebranded cask, and the state hash
    # must stay equal to the previously stamped value so the next run is
    # idempotent.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew uninstall --cask frostyard/tap/chairlift" "${WORKDIR}/brew.log"
    grep -q "brew untap frostyard/tap" "${WORKDIR}/brew.log"
    # Migration uninstalls the legacy cask; brew bundle must then run so
    # the rebranded projectbluefin/tap/chairlift actually gets installed.
    # Without this pass the machine has no ChairLift binary at all.
    grep -q "brew bundle --file=${WORKDIR}/preinstall.d/chairlift.Brewfile" "${WORKDIR}/brew.log"
    [[ "${output}" == *"migrating legacy chairlift"* ]]
    [[ "${output}" != *"Brewfiles changed"* ]]
    # State hash must stay equal to what was already stamped: brew bundle
    # did run above to install the rebranded cask, but it re-stamped the
    # same hash rather than detecting a content change.
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
    # The managed cask list now reflects the rebranded cask as owned by us
    # rather than a user-installed holdover.
    jq -e '.casks == ["projectbluefin/tap/chairlift"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: no Caskroom chairlift skips the installed-inventory query" {
    # Runs every login: without a Caskroom entry there is nothing to
    # migrate, so the unchanged-hash path must not pay for a full
    # `brew info --json=v2 --installed` inventory.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock none "" 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to do"* ]]
    run grep -q "brew info --json=v2 --installed" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
    run grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: failed installed-inventory query warns instead of silently skipping migration" {
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"
    touch "${WORKDIR}/installed-info.fail"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"warning: brew info --installed failed; skipping legacy chairlift check"* ]]
    run grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: stranded chairlift migration is idempotent on subsequent runs" {
    # After a successful migration the installed cask is projectbluefin/tap, so
    # the next boot must skip migration entirely and exit via the hash
    # early-exit. Regression guard against migration re-running on every
    # boot after success.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock projectbluefin/tap 0.12.2 0.12.2 "ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to do"* ]]
    [[ "${output}" != *"migrating legacy chairlift"* ]]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
}

@test "brew-preinstall: stranded chairlift migration failure on unchanged hash fails loud and leaves state unstamped" {
    # Regression: with the migration moved before the hash check, an
    # uninstall failure on an unchanged-hash boot must still abort the run,
    # leave the previous state hash untouched, and exit non-zero so the
    # next boot retries. A silent skip would strand the legacy cask.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap" 1

    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"failed to uninstall legacy frostyard/tap/chairlift"* ]]
    [[ "${output}" == *"will retry"* ]]
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
}

@test "brew-preinstall: external-chairlift flag skips legacy chairlift migration" {
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}" --external-chairlift
    [ "${status}" -eq 0 ]
    ! grep -q "brew uninstall --cask" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: rollback reinstalls legacy chairlift when bundle fails after migration" {
    # Regression reviewed on #1422: migration removed the legacy cask
    # before bundle, then a bundle failure (network/tap outage) left the
    # machine with no ChairLift and no retry path — the migration gate
    # on the next boot saw no cask installed, the unchanged-hash early
    # exit then ran, and the legacy binary was gone until some Brewfile
    # edit changed the hash. The script must reinstall the legacy cask
    # before exiting so the user has a working binary AND the next boot's
    # migration gate will retry.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    # bundle_rc=1 simulates a failed bundle after migration uninstalled
    # the legacy cask; install_rc=0 means the rollback succeeds.
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap" 0 1 0

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"one or more Brewfiles failed"* ]]
    [[ "${output}" == *"restoring legacy frostyard/tap/chairlift"* ]]
    # Rollback reinstalls the legacy cask before exit so the user has a
    # binary and the next boot's gate sees it installed.
    grep -q "brew install --cask frostyard/tap/chairlift" "${WORKDIR}/brew.log"
    # State must remain the previously-stamped hash so the next boot
    # retries: the migration gate picks up the reinstalled legacy cask.
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [[ "${output}" == *"migrating legacy chairlift"* ]]
}

@test "brew-preinstall: migrates a stranded ublue-os/tap chairlift even when Brewfiles unchanged" {
    # After the move to projectbluefin/tap, ublue-os/tap is a legacy source
    # too. A machine already stamped with the current hash must still get
    # migrated, and ublue-os/tap must stay tapped for other Brewfiles.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"migrating legacy chairlift (installed tap: ublue-os/tap)"* ]]
    grep -Fxq "brew uninstall --cask ublue-os/tap/chairlift" "${WORKDIR}/brew.log"
    grep -q "brew bundle --file=${WORKDIR}/preinstall.d/chairlift.Brewfile" "${WORKDIR}/brew.log"
    run grep -q "brew untap" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
}

@test "brew-preinstall: rollback reinstalls ublue-os/tap chairlift when bundle fails after migration" {
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap" 0 1 0

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"restoring legacy ublue-os/tap/chairlift"* ]]
    grep -Fxq "brew install --cask ublue-os/tap/chairlift" "${WORKDIR}/brew.log"
    run grep -q "brew untap" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
    stored_hash="$(jq -r '.hash' "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json")"
    [ "${stored_hash}" = "${current_hash}" ]
}

@test "brew-preinstall: no legacy rollback when the rebranded chairlift installed and another Brewfile failed" {
    # Only an unrelated Brewfile failed; projectbluefin/tap/chairlift is now
    # installed, so reinstalling the legacy cask would fail on the
    # already-installed token and wrongly report "no chairlift".
    write_rebranded_chairlift_brewfile
    printf 'brew "jq"\n' > "${WORKDIR}/preinstall.d/other.Brewfile"
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap" 0 0 0 1

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"one or more Brewfiles failed"* ]]
    [[ "${output}" != *"restoring legacy"* ]]
    ! grep -q "brew install --cask" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: rollback warns loudly when legacy reinstall itself fails" {
    # The reinstall is best-effort: a legacy-install failure must still
    # exit 1 and surface a clear message rather than silently swallowing
    # the failure and leaving the user with no chairlift.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap" 0 1 1

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not restore legacy"* ]]
    [[ "${output}" == *"no chairlift"* ]]
}

@test "brew-preinstall: installs chairlift on the next run when bundle and legacy restore both failed" {
    # An outage right after the legacy uninstall fails the bundle and the
    # restore alike. The next run sees no chairlift to migrate and an unchanged
    # hash, so it must resume from the pending record instead of exiting early.
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":["projectbluefin/tap/chairlift"]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap" 0 1 1
    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]

    # Back online, with no chairlift installed.
    write_chairlift_brew_mock none - 26.10.5 "ublue-os/tap projectbluefin/tap"
    BREW_LOG="${WORKDIR}/second.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew bundle --file=${WORKDIR}/preinstall.d/chairlift.Brewfile" "${WORKDIR}/second.log"
    grep -q '^projectbluefin/tap ' "${WORKDIR}/chairlift.installed"

    # That run completed, so the one after it is a no-op again.
    BREW_LOG="${WORKDIR}/third.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"nothing to do"* ]]
    run grep -q "brew bundle" "${WORKDIR}/third.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: installs chairlift on the next run when killed right after the legacy uninstall" {
    write_rebranded_chairlift_brewfile
    current_hash="$(sha256sum "${WORKDIR}/preinstall.d/chairlift.Brewfile" | cut -d' ' -f1)"
    mkdir -p "${WORKDIR}/.local/share/ublue-os"
    printf '{"hash":"%s","packages":[],"casks":[]}\n' "${current_hash}" \
        > "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap"
    # List the legacy cask, and kill the calling script once it is uninstalled.
    mv "${WORKDIR}/bin/brew" "${WORKDIR}/bin/brew-real"
    cat > "${WORKDIR}/bin/brew" << BREWMOCK
#!/usr/bin/env bash
[[ "\$*" == "list --cask" ]] && echo chairlift
"${WORKDIR}/bin/brew-real" "\$@" || exit \$?
[[ "\$1" == uninstall ]] && kill -KILL "\${PPID}"
exit 0
BREWMOCK
    chmod +x "${WORKDIR}/bin/brew"
    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 137 ]
    grep -q '^none ' "${WORKDIR}/chairlift.installed"

    write_chairlift_brew_mock none - 26.10.5 "ublue-os/tap projectbluefin/tap"
    run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q '^projectbluefin/tap ' "${WORKDIR}/chairlift.installed"
    # The replaced legacy cask does not make the new one user-owned.
    jq -e '.casks == ["projectbluefin/tap/chairlift"]' \
        "${WORKDIR}/.local/share/ublue-os/brew-preinstall-state.json"
}

@test "brew-preinstall: failed inventory snapshot leaves the legacy chairlift installed" {
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock ublue-os/tap 26.10.5 26.10.5 "ublue-os/tap projectbluefin/tap"
    sed -i '2i [[ "$*" == "list --cask" ]] && exit 1' "${WORKDIR}/bin/brew"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not snapshot installed casks"* ]]
    grep -q '^ublue-os/tap ' "${WORKDIR}/chairlift.installed"
    run grep -q "brew uninstall" "${WORKDIR}/brew.log"
    [ "${status}" -eq 1 ]
}

@test "brew-preinstall: deferred untap only runs when bundle succeeds after migration" {
    # The legacy tap must remain tapped as long as bundle might still
    # fail — only drop it once the rebranded cask is in. This is the
    # happy-path mirror of the rollback tests above: a successful bundle
    # after migration is what finally removes frostyard/tap.
    write_rebranded_chairlift_brewfile
    write_chairlift_brew_mock frostyard/tap 0.10.1 0.12.2 "frostyard/tap ublue-os/tap projectbluefin/tap"

    BREW_LOG="${WORKDIR}/brew.log" run bash "${PATCHED_SCRIPT}"
    [ "${status}" -eq 0 ]
    grep -q "brew untap frostyard/tap" "${WORKDIR}/brew.log"
}

@test "brew-preinstall: never references /dev/stderr (ENXIO under systemd)" {
    ! sed 's/#.*//' "${BREW_PREINSTALL}" | grep -q "/dev/stderr"
}
