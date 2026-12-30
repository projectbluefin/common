#!/usr/bin/env bats
# Tests for system_files/shared/usr/share/ublue-os/user-setup.hooks.d/20-oem-brew.sh
#
# The hook reads DMI vendor data, selects an OEM payload, and applies the
# selected Brewfile and post-install actions. Tests patch only its hardcoded
# system paths; production behavior is unchanged.
#
# Run: bats tests/test_oem_brew.bats

bats_require_minimum_version 1.5.0

OEM_BREW_HOOK="$BATS_TEST_DIRNAME/../system_files/shared/usr/share/ublue-os/user-setup.hooks.d/20-oem-brew.sh"
LIBSETUP_REAL="$BATS_TEST_DIRNAME/../system_files/shared/usr/lib/ublue/setup-services/libsetup.sh"
FRAMEWORK_BREWFILE="$BATS_TEST_DIRNAME/../system_files/shared/usr/share/ublue-os/oem/Framework/packages.Brewfile"
ASUS_BREWFILE="$BATS_TEST_DIRNAME/../system_files/shared/usr/share/ublue-os/oem/ASUS/packages.Brewfile"

load helpers

WORKDIR=""

setup() {
    WORKDIR="$(mktemp -d)"
    export WORKDIR
    export HOME="${WORKDIR}/home"
    mkdir -p "${HOME}/.local/share/ublue"

    # Default to an unrelated machine. Individual tests set the vendor they
    # need, so a positive test cannot pass by inheriting setup state.
    fake_dmi "${WORKDIR}" chassis_vendor=Generic sys_vendor=Generic "product_name=Generic PC"

    mkdir -p "${WORKDIR}/bin"

    # The hook calls the absolute BREW_BIN for shellenv, then calls brew from
    # PATH for bundle. Log every invocation so assertions cover full args.
    cat > "${WORKDIR}/bin/brew" << 'BREW_MOCK'
#!/usr/bin/env bash
printf 'brew %s\n' "$*" >> "${WORKDIR}/brew.log"
if [[ "$1" == "shellenv" ]]; then
    printf '# brew shellenv mock\n'
fi
BREW_MOCK
    chmod +x "${WORKDIR}/bin/brew"

    cat > "${WORKDIR}/bin/systemctl" << 'SYSTEMCTL_MOCK'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "${WORKDIR}/systemctl.log"
SYSTEMCTL_MOCK
    chmod +x "${WORKDIR}/bin/systemctl"

    # dconf mock keeps a single key value so read/reset behave like the real
    # command: write stores the last argument, reset drops the override.
    cat > "${WORKDIR}/bin/dconf" << 'DCONF_MOCK'
#!/usr/bin/env bash
printf 'dconf %s\n' "$*" >> "${WORKDIR}/dconf.log"
case "$1" in
    read) cat "${WORKDIR}/dconf-value" 2>/dev/null || true ;;
    write) printf '%s\n' "$3" > "${WORKDIR}/dconf-value" ;;
    reset) rm -f "${WORKDIR}/dconf-value" ;;
esac
DCONF_MOCK
    chmod +x "${WORKDIR}/bin/dconf"

    export PATH="${WORKDIR}/bin:${PATH}"

    mkdir -p "${WORKDIR}/oem/Framework" "${WORKDIR}/oem/ASUS"
    printf '%s\n' '# Framework Brewfile' > "${WORKDIR}/oem/Framework/packages.Brewfile"
    printf '%s\n' '# ASUS Brewfile' > "${WORKDIR}/oem/ASUS/packages.Brewfile"
}

teardown() {
    rm -rf "${WORKDIR}"
}

_patched_script() {
    local patched_script="${WORKDIR}/oem-brew-patched.sh"
    sed \
        -e "s|source /usr/lib/ublue/setup-services/libsetup.sh|source ${LIBSETUP_REAL}|" \
        -e "s|BREW_BIN=\"/home/linuxbrew/.linuxbrew/bin/brew\"|BREW_BIN=\"${WORKDIR}/bin/brew\"|" \
        -e "s|OEM_DIR=\"/usr/share/ublue-os/oem\"|OEM_DIR=\"${WORKDIR}/oem\"|" \
        -e "s|/sys/devices/virtual/dmi/id/chassis_vendor|${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor|g" \
        -e "s|/sys/devices/virtual/dmi/id/chassis_type|${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type|g" \
        -e "s|/sys/devices/virtual/dmi/id/sys_vendor|${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor|g" \
        -e "s|/sys/devices/virtual/dmi/id/product_name|${WORKDIR}/sys/devices/virtual/dmi/id/product_name|g" \
        "${OEM_BREW_HOOK}" > "${patched_script}"
    chmod +x "${patched_script}"
    printf '%s\n' "${patched_script}"
}

_assert_brew_bundle() {
    local vendor="$1"
    local expected="brew bundle --file=${WORKDIR}/oem/${vendor}/packages.Brewfile"
    grep -Fx -- "${expected}" "${WORKDIR}/brew.log"
}

@test "oem-brew: unknown vendor exits without invoking any OEM command" {
    printf '%s\n' "Dell Inc." > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    printf '%s\n' "Dell Inc." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/systemctl.log" ]
    [ ! -e "${WORKDIR}/dconf.log" ]
}

@test "oem-brew: Framework chassis vendor selects Framework Brewfile" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    _assert_brew_bundle Framework
}

@test "oem-brew: ASUS sys vendor selects ASUS Brewfile for ASUSTeK" {
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "10" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    _assert_brew_bundle ASUS
}

@test "oem-brew: ASUS sys vendor accepts the short ASUS form" {
    printf '%s\n' "ASUS Computer Inc." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "10" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    _assert_brew_bundle ASUS
}

@test "oem-brew: ASUS desktop motherboard (chassis_type 3) exits without running OEM setup" {
    printf '%s\n' "ASUS" > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "3" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"
    printf '%s\n' "asus-rog-symbolic" > "${WORKDIR}/oem/ASUS/logo"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/systemctl.log" ]
    ! grep -q '^dconf write ' "${WORKDIR}/dconf.log"
}

@test "oem-brew: ASUS desktop resets a stale ROG menu logo left by the old hook" {
    # projectbluefin/common#1776 — the pre-gating hook wrote asus-rog-symbolic
    # before the Brewfile failed, so desktop motherboards can still carry the
    # laptop logo with no later login clearing it.
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "3" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"
    printf '%s\n' "'asus-rog-symbolic'" > "${WORKDIR}/dconf-value"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    local key="/org/gnome/shell/extensions/custom-command-list/menuicon-setting"
    [ "$(cat "${WORKDIR}/dconf.log")" = "$(printf 'dconf read %s\ndconf reset %s' "${key}" "${key}")" ]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/dconf-value" ]
}

@test "oem-brew: ASUS desktop keeps a ROG logo the user picks after the reset" {
    printf '%s\n' "ASUS" > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "3" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"
    printf '%s\n' "'asus-rog-symbolic'" > "${WORKDIR}/dconf-value"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/dconf-value" ]

    # The user deliberately picks the ROG icon afterwards; the one-time reset
    # must not clear it on the next login.
    printf '%s\n' "'asus-rog-symbolic'" > "${WORKDIR}/dconf-value"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ "$(cat "${WORKDIR}/dconf-value")" = "'asus-rog-symbolic'" ]
}

@test "oem-brew: ASUS desktop leaves a non-ROG menu logo alone" {
    printf '%s\n' "ASUS" > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "3" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"
    printf '%s\n' "'ublue-logo-symbolic'" > "${WORKDIR}/dconf-value"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ "$(cat "${WORKDIR}/dconf.log")" = "dconf read /org/gnome/shell/extensions/custom-command-list/menuicon-setting" ]
    [ "$(cat "${WORKDIR}/dconf-value")" = "'ublue-logo-symbolic'" ]
}

@test "oem-brew: ASUS desktop with no menu logo override runs no dconf change" {
    printf '%s\n' "ASUS" > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "3" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ "$(cat "${WORKDIR}/dconf.log")" = "dconf read /org/gnome/shell/extensions/custom-command-list/menuicon-setting" ]
}

@test "oem-brew: ASUS with missing chassis_type exits without running OEM setup" {
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    rm -f "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
    [ ! -e "${WORKDIR}/systemctl.log" ]
    ! grep -q '^dconf write ' "${WORKDIR}/dconf.log"
}

@test "oem-brew: vendor text in sys_vendor does not spoof Framework detection" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
}

@test "oem-brew: vendor text in chassis_vendor does not spoof ASUS detection" {
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    printf '%s\n' "10" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
}

@test "oem-brew: missing brew exits cleanly and requests a retry" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    rm "${WORKDIR}/bin/brew"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"oem-brew: brew not found, will retry on next login"* ]]
}

@test "oem-brew: ASUS does not enable the removed asusd-user.service" {
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "10" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    _assert_brew_bundle ASUS
    [ ! -e "${WORKDIR}/systemctl.log" ]
}

@test "oem-brew: Framework does not enable the ASUS user service" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/systemctl.log" ]
}

@test "oem-brew: logo writes the exact dconf command arguments" {
    printf '%s\n' "ASUSTeK COMPUTER INC." > "${WORKDIR}/sys/devices/virtual/dmi/id/sys_vendor"
    printf '%s\n' "10" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_type"
    printf '%s\n' "asus-rog-symbolic" > "${WORKDIR}/oem/ASUS/logo"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    grep -Fx -- "dconf write /org/gnome/shell/extensions/custom-command-list/menuicon-setting 'asus-rog-symbolic'" \
        "${WORKDIR}/dconf.log"
    ! grep -q '^dconf reset ' "${WORKDIR}/dconf.log"
}

@test "oem-brew: Framework Desktop installs its exact WirePlumber payload" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    printf '%s\n' "Framework Desktop" > "${WORKDIR}/sys/devices/virtual/dmi/id/product_name"
    printf '%s\n' '# wireplumber config' > "${WORKDIR}/oem/Framework/51-framework-desktop.conf"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    local wp_conf="${HOME}/.config/wireplumber/wireplumber.conf.d/51-framework-desktop.conf"
    [ -f "${wp_conf}" ]
    cmp -s "${WORKDIR}/oem/Framework/51-framework-desktop.conf" "${wp_conf}"
}

@test "oem-brew: non-Desktop Framework skips the WirePlumber payload" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    printf '%s\n' "Laptop 13 (AMD Ryzen)" > "${WORKDIR}/sys/devices/virtual/dmi/id/product_name"
    printf '%s\n' '# wireplumber config' > "${WORKDIR}/oem/Framework/51-framework-desktop.conf"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${HOME}/.config/wireplumber/wireplumber.conf.d/51-framework-desktop.conf" ]
}

@test "oem-brew: missing OEM directory exits without invoking brew" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    rm -rf "${WORKDIR}/oem/Framework"

    run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/brew.log" ]
}

@test "oem-brew: shipped Framework Brewfile references upstream cask tokens" {
    # Regression guard for projectbluefin/common#1449 — the Framework OEM
    # Brewfile must use the upstream cask tokens (`framework-tool`,
    # `framework-wallpapers`) so `brew bundle` does not silently fail when
    # the hook runs on a Framework chassis. The shipped Brewfile previously
    # named the Framework system tool with an underscore (`framework_tool`)
    # that does not exist in the `ublue-os/tap` cask index, which made
    # `brew bundle` exit non-zero under `set -euo pipefail`, permanently
    # skipping the dconf logo write and the wallpapers install.
    grep -qFx 'tap "ublue-os/tap", trusted: true' "${FRAMEWORK_BREWFILE}"
    grep -qFx 'cask "ublue-os/tap/framework-tool"' "${FRAMEWORK_BREWFILE}"
    grep -qFx 'cask "ublue-os/tap/framework-wallpapers"' "${FRAMEWORK_BREWFILE}"
    run ! grep -Eq 'cask[[:space:]]+"ublue-os/tap/framework_tool"' "${FRAMEWORK_BREWFILE}"
}

@test "oem-brew: shipped ASUS Brewfile excludes sudo-requiring and daemon-dependent casks" {
    # Sibling guard to the Framework check above: ensure casks that require sudo
    # (asusctl-linux) or depend on its root daemon (rog-control-center-linux)
    # are not installed unattended by ublue-user-setup.service (no TTY for sudo).
    grep -qFx 'tap "ublue-os/tap", trusted: true' "${ASUS_BREWFILE}"
    run ! grep -Eq 'cask[[:space:]]+"ublue-os/tap/asusctl-linux"' "${ASUS_BREWFILE}"
    run ! grep -Eq 'cask[[:space:]]+"ublue-os/tap/rog-control-center-linux"' "${ASUS_BREWFILE}"
}

@test "oem-brew: Framework links wallpapers for secondary users when cask already installed" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    local caskroom="${WORKDIR}/Caskroom/framework-wallpapers/2025-12-14"
    mkdir -p "${caskroom}/images" "${caskroom}/gnome-background-properties"
    touch "${caskroom}/images/framework-day.svg"
    touch "${caskroom}/images/framework-night.svg"
    cat << 'EOF' > "${caskroom}/gnome-background-properties/framework.xml"
<?xml version="1.0"?>
<!DOCTYPE wallpapers SYSTEM "gnome-wp-list.dtd">
<wallpapers>
  <wallpaper deleted="false">
    <name>Framework</name>
    <filename>/var/home/firstuser/.local/share/backgrounds/framework/framework-day.svg</filename>
  </wallpaper>
</wallpapers>
EOF

    # Simulate secondary user where brew bundle does nothing / cask is already installed
    HOMEBREW_PREFIX="${WORKDIR}" run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]

    [ -L "${HOME}/.local/share/backgrounds/framework/framework-day.svg" ]
    [ -L "${HOME}/.local/share/backgrounds/framework/framework-night.svg" ]
    [ -f "${HOME}/.local/share/gnome-background-properties/framework.xml" ]
    grep -q "${HOME}/.local/share/backgrounds/framework/framework-day.svg" "${HOME}/.local/share/gnome-background-properties/framework.xml"
    ! grep -q "/var/home/firstuser" "${HOME}/.local/share/gnome-background-properties/framework.xml"
}

@test "oem-brew: Framework safely replaces existing wallpaper XML symlink without truncating Caskroom source" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    local caskroom="${WORKDIR}/Caskroom/framework-wallpapers/2025-12-14"
    mkdir -p "${caskroom}/images" "${caskroom}/gnome-background-properties"
    touch "${caskroom}/images/framework-day.svg"
    cat << 'EOF' > "${caskroom}/gnome-background-properties/framework.xml"
<?xml version="1.0"?>
<!DOCTYPE wallpapers SYSTEM "gnome-wp-list.dtd">
<wallpapers>
  <wallpaper deleted="false">
    <name>Framework</name>
    <filename>/var/home/firstuser/.local/share/backgrounds/framework/framework-day.svg</filename>
  </wallpaper>
</wallpapers>
EOF

    # Simulate first user who already has a symlink created by cask postflight
    mkdir -p "${HOME}/.local/share/gnome-background-properties"
    ln -sfn "${caskroom}/gnome-background-properties/framework.xml" \
        "${HOME}/.local/share/gnome-background-properties/framework.xml"

    HOMEBREW_PREFIX="${WORKDIR}" run bash "$(_patched_script)"
    [ "${status}" -eq 0 ]

    # Caskroom source must not have been truncated
    [ -s "${caskroom}/gnome-background-properties/framework.xml" ]
    grep -q "/var/home/firstuser" "${caskroom}/gnome-background-properties/framework.xml"

    # User destination must now be a regular file pointing to Caskroom images
    [ ! -L "${HOME}/.local/share/gnome-background-properties/framework.xml" ]
    [ -f "${HOME}/.local/share/gnome-background-properties/framework.xml" ]
    grep -q "${HOME}/.local/share/backgrounds/framework/framework-day.svg" "${HOME}/.local/share/gnome-background-properties/framework.xml"
}

@test "oem-brew: Framework links wallpapers even when brew bundle fails for a secondary user" {
    printf '%s\n' "Framework" > "${WORKDIR}/sys/devices/virtual/dmi/id/chassis_vendor"
    printf '%s\n' "Framework Desktop" > "${WORKDIR}/sys/devices/virtual/dmi/id/product_name"
    printf '%s\n' "framework-logo-symbolic" > "${WORKDIR}/oem/Framework/logo"
    printf '%s\n' '# wireplumber config' > "${WORKDIR}/oem/Framework/51-framework-desktop.conf"
    local caskroom="${WORKDIR}/Caskroom/framework-wallpapers/2025-12-14"
    mkdir -p "${caskroom}/images" "${caskroom}/gnome-background-properties"
    touch "${caskroom}/images/framework-day.svg"
    cat << 'EOF' > "${caskroom}/gnome-background-properties/framework.xml"
<?xml version="1.0"?>
<!DOCTYPE wallpapers SYSTEM "gnome-wp-list.dtd">
<wallpapers>
  <wallpaper deleted="false">
    <name>Framework</name>
    <filename>/var/home/firstuser/.local/share/backgrounds/framework/framework-day.svg</filename>
  </wallpaper>
</wallpapers>
EOF

    # Secondary user on the shared prefix: brew bundle cannot write it and fails.
    # Under `set -euo pipefail` the hook must still have linked the wallpapers first,
    # otherwise a failed bundle aborts before the symlinks exist.
    cat > "${WORKDIR}/bin/brew" << 'BREW_MOCK_FAIL'
#!/usr/bin/env bash
printf 'brew %s\n' "$*" >> "${WORKDIR}/brew.log"
if [[ "$1" == "shellenv" ]]; then
    printf '# brew shellenv mock\n'
    exit 0
fi
if [[ "$1" == "bundle" ]]; then
    echo "Error: /home/linuxbrew/.linuxbrew is not writable" >&2
    exit 1
fi
BREW_MOCK_FAIL
    chmod +x "${WORKDIR}/bin/brew"

    HOMEBREW_PREFIX="${WORKDIR}" run bash "$(_patched_script)"
    [ "${status}" -ne 0 ]

    # The failing bundle aborts before the version commit, but linking already ran.
    grep -q "brew bundle" "${WORKDIR}/brew.log"
    [ -L "${HOME}/.local/share/backgrounds/framework/framework-day.svg" ]
    [ -f "${HOME}/.local/share/gnome-background-properties/framework.xml" ]
    grep -q "${HOME}/.local/share/backgrounds/framework/framework-day.svg" "${HOME}/.local/share/gnome-background-properties/framework.xml"
    grep -Fx -- "dconf write /org/gnome/shell/extensions/custom-command-list/menuicon-setting 'framework-logo-symbolic'" \
        "${WORKDIR}/dconf.log"
    local wp_conf="${HOME}/.config/wireplumber/wireplumber.conf.d/51-framework-desktop.conf"
    [ -f "${wp_conf}" ]
    cmp -s "${WORKDIR}/oem/Framework/51-framework-desktop.conf" "${wp_conf}"
}
