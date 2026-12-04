#!/usr/bin/env bash

# shellcheck disable=SC1091
source /usr/lib/ublue/setup-services/libsetup.sh

BREW_BIN="/home/linuxbrew/.linuxbrew/bin/brew"
OEM_DIR="/usr/share/ublue-os/oem"

# Normalize DMI vendor strings to canonical oem/ directory name.
# chassis_vendor covers Framework; sys_vendor covers ASUS.
# Add a case arm + oem/<Name>/ directory to support a new OEM.
CHASSIS_VENDOR=$(cat /sys/devices/virtual/dmi/id/chassis_vendor 2>/dev/null || true)
CHASSIS_TYPE=$(cat /sys/devices/virtual/dmi/id/chassis_type 2>/dev/null || true)
SYS_VENDOR=$(cat /sys/devices/virtual/dmi/id/sys_vendor 2>/dev/null || true)
PRODUCT_NAME=$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || true)

# Older hook versions set the ASUS ROG menu logo on every ASUS machine, before
# the OEM Brewfile could fail, so desktop motherboards that are excluded below
# can still carry that logo. Drop the stale override only while the key still
# holds the ROG logo, then record the attempt under its own stamp so a ROG logo
# the user picks afterwards is kept. Any other icon choice is left alone.
clear_stale_asus_logo() {
    local key="/org/gnome/shell/extensions/custom-command-list/menuicon-setting"
    local current
    command -v dconf > /dev/null 2>&1 || return 0
    version-script-check oem-asus-logo-reset user 1 || return 0
    current=$(dconf read "${key}" 2>/dev/null) || return 0
    if [[ "${current}" == "'asus-rog-symbolic'" ]]; then
        dconf reset "${key}" || return 0
        echo "oem-brew: cleared stale ASUS ROG menu logo on a non-laptop chassis"
    fi
    version-script-commit oem-asus-logo-reset user 1
}

case "${CHASSIS_VENDOR}:${SYS_VENDOR}" in
    Framework:*)
        VENDOR="Framework"
        ;;
    *:ASUSTeK*|*:ASUS*)
        # Limit ASUS OEM setup to laptops, convertibles, and handhelds so
        # desktop motherboards (e.g. chassis_type 3) are not treated as ROG laptops.
        # 8=Portable, 9=Laptop, 10=Notebook, 11=Hand Held, 14=Sub Notebook,
        # 30=Tablet, 31=Convertible, 32=Detachable.
        case "${CHASSIS_TYPE}" in
            8|9|10|11|14|30|31|32) VENDOR="ASUS" ;;
            *)
                clear_stale_asus_logo
                exit 0
                ;;
        esac
        ;;
    *)
        exit 0
        ;;
esac

[[ -d "${OEM_DIR}/${VENDOR}" ]] || exit 0

# Check brew before version-script-check: if brew is absent on first login we must
# not record completion — the version is only committed once the body succeeds.
if [[ ! -x "${BREW_BIN}" ]]; then
    echo "oem-brew: brew not found, will retry on next login"
    exit 0
fi

set -xeuo pipefail
eval "$("${BREW_BIN}" shellenv)"

# Multi-user Framework wallpaper linking:
# In a multi-user setup with a shared Homebrew prefix (/home/linuxbrew/.linuxbrew),
# users logging in after the first see framework-wallpapers already installed and
# Homebrew does not rerun the cask postflight for secondary accounts.
# Ensure every Framework user has wallpapers linked into their ~/.local/share.
# This runs BEFORE the version-gated brew bundle on purpose: a secondary user cannot
# write the shared prefix, so brew bundle fails, and under `set -euo pipefail` a bundle
# placed first would abort the hook before these symlinks exist.
if [[ "${VENDOR}" == "Framework" ]]; then
    CASKROOM_DIR="${HOMEBREW_PREFIX:-/home/linuxbrew/.linuxbrew}/Caskroom/framework-wallpapers"
    if [[ -d "${CASKROOM_DIR}" ]]; then
        # Find the newest installed version directory
        LATEST_VERSION_DIR=$(find "${CASKROOM_DIR}" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' | sort -V | tail -n1)
        if [[ -n "${LATEST_VERSION_DIR}" && -d "${LATEST_VERSION_DIR}" ]]; then
            install -d "${HOME}/.local/share/backgrounds/framework"
            install -d "${HOME}/.local/share/gnome-background-properties"
            if [[ -d "${LATEST_VERSION_DIR}/images" ]]; then
                for img in "${LATEST_VERSION_DIR}"/images/*; do
                    [[ -f "${img}" ]] && ln -sfn "${img}" "${HOME}/.local/share/backgrounds/framework/$(basename "${img}")"
                done
            fi
            # GNOME background property XMLs rewritten during cask install reference
            # the first user's home directory. Point them to the per-user backgrounds dir
            # for all users so selections remain valid across cask upgrades.
            # Note: Write to a temp file and mv -f into place so existing symlinks
            # created by the cask postflight are replaced rather than followed and truncated.
            # These regular-file copies outlive a cask uninstall.
            if [[ -d "${LATEST_VERSION_DIR}/gnome-background-properties" ]]; then
                for prop in "${LATEST_VERSION_DIR}"/gnome-background-properties/*.xml; do
                    [[ -f "${prop}" ]] || continue
                    dest="${HOME}/.local/share/gnome-background-properties/$(basename "${prop}")"
                    tmp="${dest}.tmp.$$"
                    sed -E "s|/[^<\"]*/\.local/share/backgrounds/framework/|${HOME}/.local/share/backgrounds/framework/|g" \
                        "${prop}" > "${tmp}" && mv -f "${tmp}" "${dest}"
                done
            fi
        fi
    fi
fi

if [[ "${VENDOR}" == "Framework" && "${PRODUCT_NAME}" == "Framework Desktop" ]] && \
    [[ -f "${OEM_DIR}/${VENDOR}/51-framework-desktop.conf" ]]; then
    install -d "${HOME}/.config/wireplumber/wireplumber.conf.d"
    install -m 0644 "${OEM_DIR}/${VENDOR}/51-framework-desktop.conf" \
        "${HOME}/.config/wireplumber/wireplumber.conf.d/51-framework-desktop.conf"
fi

if version-script-check "oem-${VENDOR}" user 2; then
    # Per-user setup runs before the bundle: a secondary user cannot write the
    # shared prefix, so the bundle fails and set -e would abort the hook.
    if [[ -f "${OEM_DIR}/${VENDOR}/logo" ]]; then
        dconf write /org/gnome/shell/extensions/custom-command-list/menuicon-setting \
            "'$(cat "${OEM_DIR}/${VENDOR}/logo")'"
    fi

    brew bundle --file="${OEM_DIR}/${VENDOR}/packages.Brewfile"

    # Record success only after brew bundle ran, so a failed install retries on
    # the next login instead of being permanently skipped.
    version-script-commit "oem-${VENDOR}" user 2
fi
