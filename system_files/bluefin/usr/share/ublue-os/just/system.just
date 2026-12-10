# vim: set ft=make :
# This file should only contain bluefin specific stuff

# Configure Bluefin-CLI Terminal Experience with Brew
# Only installs brew packages when enabling bling (not when disabling)
[group('System')]
[no-exit-message]
bluefin-cli:
    #!/usr/bin/env bash
    set -e
    BLING_SRC_DIR="/usr/share/ublue-os/bling"
    BLING_SCRIPT="bling.sh"
    SHELL_NAME="$(basename "${SHELL}")"
    case "${SHELL_NAME}" in
        fish)
            BLING_SCRIPT="bling.fish"
            TARGET_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish"
            ;;
        zsh)
            TARGET_FILE="${ZDOTDIR:-$HOME}/.zshrc"
            ;;
        bash)
            TARGET_FILE="${HOME}/.bashrc"
            ;;
        *)
            echo "Unknown shell: ${SHELL_NAME}"
            exit 1
            ;;
    esac
    # Check if bling is currently installed before toggling
    BLING_WAS_INSTALLED=1
    if [ -f "${TARGET_FILE}" ] && grep -q "source ${BLING_SRC_DIR}/${BLING_SCRIPT}" "${TARGET_FILE}" 2>/dev/null; then
        BLING_WAS_INSTALLED=0
    fi
    # Toggle bling (ublue-bling will remove if installed, add if not)
    ublue-bling
    # Only install brew packages when enabling (bling was not installed before)
    if [ "${BLING_WAS_INSTALLED}" -ne 0 ]; then
        brew bundle --file=/usr/share/ublue-os/homebrew/cli.Brewfile
    fi

# Set up the VM stack: virt-manager flatpak + QEMU extension (UEFI, TPM, USB passthrough)
[group('System')]
setup-vms:
    #!/usr/bin/env bash
    set -euo pipefail
    flatpak install --system --noninteractive flathub \
        org.virt_manager.virt-manager \
        org.virt_manager.virt_manager.Extension.Qemu
    /usr/libexec/ensure-libvirt-session-config
    echo "VM stack ready. Supports: Linux/Windows VMs, Windows 11 (UEFI + TPM), USB passthrough."

# Toggle the VM stack on or off
[group('System')]
toggle-vms:
    #!/usr/bin/env bash
    set -euo pipefail
    if flatpak list --system --columns=application 2>/dev/null | grep -q "org.virt_manager.virt-manager"; then
        gum confirm "Remove the VM stack (virt-manager + QEMU)?" || exit 0
        flatpak uninstall --system --noninteractive \
            org.virt_manager.virt-manager \
            org.virt_manager.virt_manager.Extension.Qemu 2>/dev/null || true
        sed -i '/uri_default.*session/d' "${HOME}/.config/libvirt/libvirt.conf" 2>/dev/null || true
        echo "VM stack removed."
    else
        gum confirm "Install the VM stack (virt-manager + QEMU)?" || exit 0
        just --justfile "{{ justfile() }}" setup-vms
    fi

# Preview Bazaar curated config from a local common checkout
# Usage: ujust bazaar-preview /path/to/common
[group('System')]
bazaar-preview $source=invocation_directory():
    #!/usr/bin/env bash
    set -euo pipefail
    SRC_DIR="${source}"
    BAZAAR_DIR="${SRC_DIR}/system_files/bluefin/etc/bazaar"
    for f in bazaar.yaml curated.yaml blocklist.yaml; do
        if [[ ! -f "${BAZAAR_DIR}/${f}" ]]; then
            echo "Missing ${BAZAAR_DIR}/${f}"
            echo "Usage: ujust bazaar-preview /path/to/common"
            exit 1
        fi
    done
    sudo -v
    flatpak info io.github.kolunmi.Bazaar >/dev/null

    BRANDING_DIR="${SRC_DIR}/bluefin-branding/system_files/etc/bazaar"
    if [[ -d "${BRANDING_DIR}" ]]; then
        sudo install -d -m0755 /etc/bazaar
        sudo install -m0644 "${BRANDING_DIR}"/*.jxl /etc/bazaar/
    fi
    sudo install -d -m0755 /etc/bazaar
    sudo install -m0644 "${BAZAAR_DIR}/bazaar.yaml" /etc/bazaar/bazaar.yaml
    sudo install -m0644 "${BAZAAR_DIR}/curated.yaml" /etc/bazaar/curated.yaml
    sudo install -m0644 "${BAZAAR_DIR}/blocklist.yaml" /etc/bazaar/blocklist.yaml
    systemctl --user restart bazaar.service || systemctl --user start bazaar.service || true
    if command -v setsid >/dev/null 2>&1; then
        setsid -f flatpak run io.github.kolunmi.Bazaar >/dev/null 2>&1
    else
        nohup flatpak run io.github.kolunmi.Bazaar >/dev/null 2>&1 &
    fi
    echo "Bazaar preview updated and launched in background."

# Check Secure Boot status and key enrollment
[group('System')]
check-sb-key:
    #!/usr/bin/bash
    echo "== Secure Boot Status =="
    if [ -d /sys/firmware/efi ]; then
        if command -v mokutil &> /dev/null; then
            mokutil --sb-state
        else
            echo "mokutil not available — checking EFI vars..."
            if [ -f /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c ]; then
                SB=$(od -An -t u1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c | awk '{print $NF}')
                [ "$SB" = "1" ] && echo "SecureBoot is enabled" || echo "SecureBoot is disabled"
            else
                echo "Cannot determine Secure Boot status"
            fi
        fi
        echo ""
        echo "== Machine Owner Key (MOK) Status =="
        if command -v mokutil &> /dev/null; then
            mokutil --list-enrolled 2>/dev/null | head -6 || echo "No MOK keys enrolled or mokutil requires sudo"
        fi
        echo ""
        echo "== Kernel Signature =="
        uname -r
        if command -v sbverify &> /dev/null; then
            sbverify --list /boot/vmlinuz-$(uname -r) 2>/dev/null || echo "sbverify not available (install sbsigntools)"
        fi
    else
        echo "Not an EFI system — Secure Boot does not apply."
    fi

# Show the Secure Boot setup: shim, boot entry, signing key, and lockdown
[group('System')]
secure-boot-status:
    #!/usr/bin/env bash
    set -euo pipefail
    DAKOTA_SECURE_BOOT="${DAKOTA_SECURE_BOOT:-/usr/libexec/dakota-secure-boot}"
    UTAH_SECURE_BOOT="${UTAH_SECURE_BOOT:-/usr/libexec/utah-secure-boot}"
    if [ -x "${DAKOTA_SECURE_BOOT}" ]; then
        exec sudo "${DAKOTA_SECURE_BOOT}" status
    elif [ -x "${UTAH_SECURE_BOOT}" ]; then
        exec "${UTAH_SECURE_BOOT}" status
    else
        echo "This image does not ship a Secure Boot helper." >&2
        exit 1
    fi

# Check whether this system meets Easy Anti-Cheat for Linux v2 requirements
[group('System')]
check-anticheat:
    #!/usr/bin/env bash
    set -euo pipefail
    DAKOTA_SECURE_BOOT="${DAKOTA_SECURE_BOOT:-/usr/libexec/dakota-secure-boot}"
    UTAH_SECURE_BOOT="${UTAH_SECURE_BOOT:-/usr/libexec/utah-secure-boot}"
    if [ -x "${DAKOTA_SECURE_BOOT}" ]; then
        exec "${DAKOTA_SECURE_BOOT}" check
    elif [ -x "${UTAH_SECURE_BOOT}" ]; then
        exec "${UTAH_SECURE_BOOT}" anticheat
    else
        echo "This image does not ship a Secure Boot helper." >&2
        exit 1
    fi

# Seal TPM disk unlock to the current boot state, after firmware or Secure Boot changes
[group('System')]
reseal-tpm-unlock:
    #!/usr/bin/env bash
    set -euo pipefail
    DAKOTA_SECURE_BOOT="${DAKOTA_SECURE_BOOT:-/usr/libexec/dakota-secure-boot}"
    UTAH_SECURE_BOOT="${UTAH_SECURE_BOOT:-/usr/libexec/utah-secure-boot}"
    if [ -x "${DAKOTA_SECURE_BOOT}" ]; then
        exec sudo "${DAKOTA_SECURE_BOOT}" reseal
    elif [ -x "${UTAH_SECURE_BOOT}" ]; then
        exec "${UTAH_SECURE_BOOT}" reseal
    else
        echo "This image does not ship a Secure Boot helper." >&2
        exit 1
    fi

# Allow per-process network statistics (Mission Center, nethogs) for all users
[group('System')]
toggle-network-monitoring:
    #!/usr/bin/env bash
    set -euo pipefail
    UNIT="usr-bin-nethogs.mount"
    if ! systemctl cat -- "${UNIT}" &>/dev/null; then
        echo "This image does not ship nethogs or the ${UNIT} unit." >&2
        exit 1
    fi
    if [ ! -t 0 ]; then
        echo "Interactive terminal required" >&2
        exit 1
    fi
    if systemctl is-enabled --quiet "${UNIT}" 2>/dev/null; then
        echo "Per-process network monitoring is enabled."
        gum confirm "Disable it?" || exit 0
        sudo systemctl disable --now "${UNIT}"
        gum style --foreground 245 "Disabled. nethogs now needs sudo; restart Mission Center to apply."
    else
        echo "Per-process network monitoring is disabled."
        echo "Enabling lets every local user run nethogs with packet-capture access (cap_net_raw)."
        gum confirm "Enable it?" || exit 0
        sudo systemctl enable --now "${UNIT}"
        gum style --foreground 82 "✓ Enabled. Restart Mission Center to see per-process network usage."
    fi

# Show current kernel parameters and explain how to add persistent ones
[group('System')]
kargs:
    #!/usr/bin/env bash
    set -euo pipefail
    OS_NAME="This image"
    OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
    if [[ -r "${OS_RELEASE_FILE}" ]]; then
        # shellcheck source=/dev/null
        OS_NAME="$(. "${OS_RELEASE_FILE}" && printf '%s' "${NAME:-This image}")"
    fi
    echo "=== Current kernel parameters ==="
    tr ' ' '\n' < "${PROC_CMDLINE_FILE:-/proc/cmdline}"
    echo ""
    echo "=== Adding persistent kernel parameters ==="
    echo "${OS_NAME} uses bootc — /usr is read-only so you cannot"
    echo "write to /usr/lib/bootc/kargs.d/ at runtime."
    echo ""
    echo "Options:"
    echo "  1. For a one-time test (lost on next upgrade):"
    echo "     Edit the current BLS entry in /boot/loader/entries/ and add"
    echo "     your parameter to the 'options' line, then reboot."
    echo ""
    echo "  2. For persistent kargs across upgrades, create a local image layer"
    echo "     with a file at /usr/lib/bootc/kargs.d/99-custom.toml containing:"
    echo "     [kargs]"
    echo "     append = [\"your.karg=value\"]"

# Mount a drive persistently using a systemd.mount unit
[group('System')]
mount-drive:
    #!/usr/bin/env bash
    set -euo pipefail
    OS_NAME="this image"
    OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
    if [[ -r "${OS_RELEASE_FILE}" ]]; then
        # shellcheck source=/dev/null
        OS_NAME="$(. "${OS_RELEASE_FILE}" && printf '%s' "${NAME:-this image}")"
    fi
    echo "This creates a systemd .mount unit in /etc/systemd/system/"
    echo "which survives upgrades. GNOME Disks cannot write /etc/fstab on ${OS_NAME}."
    echo ""

    DEVICE="$(gum input --placeholder "/dev/nvme1n1p1 or UUID=xxxx-xxxx")"
    [[ -z "${DEVICE}" ]] && echo "No device entered." && exit 1

    MOUNTPOINT="$(gum input --placeholder "/mnt/data")"
    [[ -z "${MOUNTPOINT}" ]] && echo "No mountpoint entered." && exit 1

    FSTYPE="$(gum choose --header="Filesystem type?" "auto" "ext4" "btrfs" "xfs" "vfat" "ntfs")"

    # systemd unit name is derived from mount point (/ -> -, leading - dropped)
    UNIT_NAME="$(systemd-escape --path --suffix=mount "${MOUNTPOINT}")"

    sudo mkdir -p "${MOUNTPOINT}"
    sudo tee "/etc/systemd/system/${UNIT_NAME}" > /dev/null <<EOF
    [Unit]
    Description=Mount ${DEVICE} at ${MOUNTPOINT}

    [Mount]
    What=${DEVICE}
    Where=${MOUNTPOINT}
    Type=${FSTYPE}
    Options=defaults

    [Install]
    WantedBy=multi-user.target
    EOF

    sudo systemctl daemon-reload
    sudo systemctl enable --now "${UNIT_NAME}"
    echo "Mounted ${DEVICE} at ${MOUNTPOINT} and enabled on boot."

# Open the image issue tracker in your browser.
# Usage: ujust file-issue
[group('System')]
file-issue:
    #!/usr/bin/bash
    set -euo pipefail
    IMAGE_INFO_FILE="${IMAGE_INFO_FILE:-/usr/share/ublue-os/image-info.json}"
    IMAGE_NAME=""
    IMAGE_TAG=""
    if [[ -r "${IMAGE_INFO_FILE}" ]]; then
        IMAGE_NAME="$(jq -r '.["image-name"] // empty' < "${IMAGE_INFO_FILE}")"
        IMAGE_TAG="$(jq -r '.["image-tag"] // empty' < "${IMAGE_INFO_FILE}")"
    fi
    REPO="$("${UBLUE_IMAGE_REPO_BIN:-/usr/libexec/ublue-image-repo}" \
        --default "projectbluefin/common" "${IMAGE_NAME}" "${IMAGE_TAG}")"
    TEMPLATE="$(gum choose "Bug report" "Feature request" "Help this project")" || exit 0
    case "${TEMPLATE}" in
        Bug*)     URL="https://github.com/${REPO}/issues/new?template=bug-report.yml" ;;
        Feature*) URL="https://github.com/${REPO}/issues/new?template=feature-request.yml" ;;
        Help*)    URL="https://github.com/${REPO}/issues/new?template=help-this-project.yml" ;;
        *)        exit 0 ;;
    esac
    # projectbluefin/utah has no .github/ISSUE_TEMPLATE, so a ?template= link
    # opens a broken form there; send Utah users to the plain new-issue page.
    case "${REPO}" in
        projectbluefin/utah) URL="${URL%%\?*}" ;;
    esac
    echo "Opening: ${URL}"
    xdg-open "${URL}" 2>/dev/null || echo "Could not open browser. Visit: ${URL}"

# Confirm you also experience an issue ("me too" with system context).
# Usage: ujust confirm 531
[group('System')]
confirm issue_number:
    #!/usr/bin/bash
    set -euo pipefail

    ISSUE="{{ issue_number }}"
    IMAGE_INFO_FILE="${IMAGE_INFO_FILE:-/usr/share/ublue-os/image-info.json}"
    IMAGE_NAME=""
    IMAGE_TAG=""
    if [[ -r "${IMAGE_INFO_FILE}" ]]; then
        IMAGE_NAME="$(jq -r '.["image-name"] // empty' < "${IMAGE_INFO_FILE}")"
        IMAGE_TAG="$(jq -r '.["image-tag"] // empty' < "${IMAGE_INFO_FILE}")"
    fi
    REPO="$("${UBLUE_IMAGE_REPO_BIN:-/usr/libexec/ublue-image-repo}" \
        --default "projectbluefin/common" "${IMAGE_NAME}" "${IMAGE_TAG}")"

    echo "📋 Confirming you also experience issue #${ISSUE}..."
    echo ""

    # Collect lightweight system fingerprint
    BOOTC_JSON="$(sudo bootc status --json 2>/dev/null || echo '{}')"
    BOOTED_IMAGE="$(echo "${BOOTC_JSON}" | jq -r '.status.booted.image.image.image // "unknown"')"
    BOOTED_DIGEST="$(echo "${BOOTC_JSON}" | jq -r '.status.booted.imageDigest // "unknown"')"
    KERNEL_VER="$(uname -r)"
    ARCH="$(uname -m)"
    FAILED_UNITS="$(systemctl list-units --state=failed --no-legend --plain 2>/dev/null \
                   | awk '{print $1}' | head -10 || echo "")"

    MACHINE_ID_FILE="${MACHINE_ID_FILE:-/etc/machine-id}"
    if [[ -r "${MACHINE_ID_FILE}" ]]; then
        HOST_ID="$(printf 'ujust-confirm:%s' "$(cat "${MACHINE_ID_FILE}")" | sha256sum | cut -c1-8)"
    else
        HOST_ID="unknown"
    fi

    # Build the comment
    COMMENT="$(cat <<EOF
    ### ✋ I also experience this issue

    | Field | Value |
    |-------|-------|
    | Image | \`${BOOTED_IMAGE}\` |
    | Digest | \`${BOOTED_DIGEST}\` |
    | Kernel | \`${KERNEL_VER}\` |
    | Arch | \`${ARCH}\` |
    | Device ID | \`${HOST_ID}\` |
    EOF
    )"
    if [[ -n "${FAILED_UNITS}" ]]; then
        COMMENT+="$(cat <<EOF

    **Failed units:** $(echo "${FAILED_UNITS}" | tr '\n' ',' | sed 's/,$//')

    EOF
    )"
    fi
    COMMENT+="$(cat <<EOF

    _Submitted via \`ujust confirm ${ISSUE}\`_

    EOF
    )"

    # Show user what will be posted
    echo "${COMMENT}"
    echo ""

    if ! gum confirm "Post this as a comment on issue #${ISSUE}?"; then
        echo "Cancelled."
        exit 0
    fi

    if gh auth status --active &>/dev/null; then
        gh issue comment "${ISSUE}" --repo "${REPO}" --body "${COMMENT}"
        echo ""
        echo "✅ Confirmation posted on issue #${ISSUE}"
    else
        echo ""
        if command -v wl-copy &>/dev/null; then
            printf '%s' "${COMMENT}" | wl-copy
            echo "📋 Copied to clipboard! Paste it as a comment on:"
        else
            echo "📋 Copy the text above and paste it as a comment on:"
        fi
        echo "  https://github.com/${REPO}/issues/${ISSUE}"
        echo ""
        echo "Or authenticate gh first: gh auth login"
    fi

# Verify that a fix works on your hardware after upgrading.
# Usage: ujust verify 531
[group('System')]
verify issue_number:
    #!/usr/bin/bash
    set -euo pipefail

    ISSUE="{{ issue_number }}"
    IMAGE_INFO_FILE="${IMAGE_INFO_FILE:-/usr/share/ublue-os/image-info.json}"
    IMAGE_NAME=""
    IMAGE_TAG=""
    if [[ -r "${IMAGE_INFO_FILE}" ]]; then
        IMAGE_NAME="$(jq -r '.["image-name"] // empty' < "${IMAGE_INFO_FILE}")"
        IMAGE_TAG="$(jq -r '.["image-tag"] // empty' < "${IMAGE_INFO_FILE}")"
    fi
    REPO="$("${UBLUE_IMAGE_REPO_BIN:-/usr/libexec/ublue-image-repo}" \
        --default "projectbluefin/common" "${IMAGE_NAME}" "${IMAGE_TAG}")"

    echo "🔍 Verifying fix for issue #${ISSUE}..."
    echo ""

    # Fetch issue context if gh is available
    ISSUE_TITLE=""
    VERIFY_STEPS=""
    if gh auth status --active &>/dev/null; then
        ISSUE_TITLE="$(gh issue view "${ISSUE}" --repo "${REPO}" --json title --jq '.title' 2>/dev/null || echo "")"
        ISSUE_BODY="$(gh issue view "${ISSUE}" --repo "${REPO}" --json body --jq '.body' 2>/dev/null || echo "")"
        # Extract verify-steps block (between ```verify and ```)
        VERIFY_STEPS="$(echo "${ISSUE_BODY}" | sed -n '/^```verify/,/^```/p' | sed '1d;$d' || echo "")"
    fi

    if [[ -n "${ISSUE_TITLE}" ]]; then
        echo "Issue: #${ISSUE} — ${ISSUE_TITLE}"
        echo ""
    fi

    if [[ -n "${VERIFY_STEPS}" ]]; then
        echo "── Verification steps from maintainer ──"
        echo "${VERIFY_STEPS}"
        echo "─────────────────────────────────────────"
        echo ""
        echo "Please check the steps above on your system."
        echo ""
    else
        echo "No specific verify-steps found in the issue."
        echo "Check whether the bug you experienced is still present after upgrading."
        echo ""
    fi

    # Ask user for their verdict
    VERDICT="$(gum choose "✅ Fixed — bug is gone" "❌ Still broken" "⚠️ Different behavior" "ℹ️ Cannot confirm (did not have the bug)")" || exit 0

    case "${VERDICT}" in
        *Fixed*) RESULT="fixed" ; EMOJI="✅" ;;
        *broken*) RESULT="still-broken" ; EMOJI="❌" ;;
        *Different*) RESULT="different" ; EMOJI="⚠️" ;;
        *) RESULT="cannot-confirm" ; EMOJI="ℹ️" ;;
    esac

    # Collect system context
    BOOTC_JSON="$(sudo bootc status --json 2>/dev/null || echo '{}')"
    BOOTED_IMAGE="$(echo "${BOOTC_JSON}" | jq -r '.status.booted.image.image.image // "unknown"')"
    BOOTED_DIGEST="$(echo "${BOOTC_JSON}" | jq -r '.status.booted.imageDigest // "unknown"')"
    KERNEL_VER="$(uname -r)"
    ARCH="$(uname -m)"

    MACHINE_ID_FILE="${MACHINE_ID_FILE:-/etc/machine-id}"
    if [[ -r "${MACHINE_ID_FILE}" ]]; then
        HOST_ID="$(printf 'ujust-verify:%s' "$(cat "${MACHINE_ID_FILE}")" | sha256sum | cut -c1-8)"
    else
        HOST_ID="unknown"
    fi

    # Optional: collect relevant journal if user wants
    JOURNAL_SNIPPET=""
    if [[ "${RESULT}" == "still-broken" || "${RESULT}" == "different" ]]; then
        if gum confirm "Include recent journal logs for debugging? (last 50 lines of relevant services)" --default=false; then
            JOURNAL_SNIPPET="$(journalctl --no-pager -b -n 50 --priority=err..emerg 2>/dev/null \
                | sed -E 's|/home/[^/[:space:]]+/|/home/<redacted>/|g' \
                | sed -E 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g' || echo "")"
        fi
    fi

    # Build the verification comment
    COMMENT="$(cat <<EOF
    ### ${EMOJI} Verification: **${RESULT}**

    | Field | Value |
    |-------|-------|
    | Image | \`${BOOTED_IMAGE}\` |
    | Digest | \`${BOOTED_DIGEST}\` |
    | Kernel | \`${KERNEL_VER}\` |
    | Arch | \`${ARCH}\` |
    | Device ID | \`${HOST_ID}\` |
    EOF
    )"
    if [[ -n "${JOURNAL_SNIPPET}" ]]; then
        COMMENT+="$(cat <<EOF

    <details><summary>Journal (errors, last 50 lines)</summary>

    \`\`\`
    ${JOURNAL_SNIPPET}
    \`\`\`
    </details>

    EOF
    )"
    fi
    COMMENT+="$(cat <<EOF

    _Submitted via \`ujust verify ${ISSUE}\`_

    EOF
    )"

    # Show user what will be posted
    echo ""
    echo "${COMMENT}"
    echo ""

    if ! gum confirm "Post this verification on issue #${ISSUE}?"; then
        echo "Cancelled. You can paste the text above manually."
        exit 0
    fi

    if gh auth status --active &>/dev/null; then
        gh issue comment "${ISSUE}" --repo "${REPO}" --body "${COMMENT}"
        echo ""
        echo "✅ Verification posted on issue #${ISSUE}"
        echo ""
        echo "Thank you for helping confirm whether this fix works!"
    else
        echo ""
        if command -v wl-copy &>/dev/null; then
            printf '%s' "${COMMENT}" | wl-copy
            echo "📋 Copied to clipboard! Paste it as a comment on:"
        else
            echo "📋 Copy the text above and paste it as a comment on:"
        fi
        echo "  https://github.com/${REPO}/issues/${ISSUE}"
        echo ""
        echo "Or authenticate gh first: gh auth login"
    fi
