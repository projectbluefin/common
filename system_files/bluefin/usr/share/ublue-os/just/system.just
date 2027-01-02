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
            org.virt_manager.virt_manager.Extension.Qemu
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
    if [[ -f "${BAZAAR_DIR}/hooks.py" ]]; then
        sudo install -m0755 "${BAZAAR_DIR}/hooks.py" /etc/bazaar/hooks.py
    fi
    flatpak kill io.github.kolunmi.Bazaar 2>/dev/null || true
    systemctl --user restart bazaar.service || systemctl --user start bazaar.service || true
    sleep 0.5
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
    _scrub_privacy() {
        local hostname_file="${HOSTNAME_FILE:-/etc/hostname}"
        local local_host local_user
        local_host="$(tr -d '[:space:]' < "${hostname_file}" 2>/dev/null || true)"
        [[ -n "${local_host}" ]] || local_host="$(hostname 2>/dev/null || true)"
        local_user="${USER:-$(id -un 2>/dev/null || true)}"

        local host_sed=() user_sed=()
        if [[ -n "${local_host}" ]]; then
            local host_re host_esc_re
            host_re="$(printf '%s' "${local_host}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g')"
            host_sed=(-e "s/${host_re}/<hostname>/Ig")
            if [[ "${local_host}" == *-* ]]; then
                host_esc_re="$(printf '%s' "${local_host}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g; s/-/\\\\x2d/g')"
                host_sed+=(-e "s/${host_esc_re}/<hostname>/Ig")
            fi
        fi
        if [[ -n "${local_user}" && "${local_user}" != "root" ]]; then
            local user_re user_esc_re
            user_re="$(printf '%s' "${local_user}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g')"
            user_sed=(-e "s/\\<${user_re}\\>/<user>/g")
            if [[ "${local_user}" == *-* ]]; then
                user_esc_re="$(printf '%s' "${local_user}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g; s/-/\\\\x2d/g')"
                user_sed+=(-e "s/\\<${user_esc_re}\\>/<user>/g")
            fi
        fi

        sed -E \
            -e 's#(/var)?/home/[^/[:space:]:;,"'\''()<>]+#\1/home/<redacted>#g' \
            -e 's#\<(by-id/|by\\{1,2}x2did-)[^][:space:]"'\''`()[{}<>,;/]+(\.(service|socket|target|mount|automount|swap|timer|path|slice|scope|device))#\1<serial>\2#g' \
            -e 's#\<(by-id/|by\\{1,2}x2did-)[^][:space:]"'\''`()[{}<>,;/]+#\1<serial>#g' \
            -e 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g' \
            -e 's/\<((en|wl|ww)x[0-9A-Fa-f]{12}|dev(_[0-9A-Fa-f]{2}){6})\>/<mac>/g' \
            -e 's/(^|[^0-9A-Fa-f:])([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}([^0-9A-Fa-f:]|$)/\1<mac>\3/g' \
            -e 's/(^|[^0-9A-Fa-f:])([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}([^0-9A-Fa-f:]|$)/\1<mac>\3/g' \
            -e 's/(^|[^0-9A-Za-z:])([0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}([^0-9A-Za-z:]|$)/\1<ipv6>\3/g' \
            -e 's/(^|[^0-9A-Za-z:])([0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}([^0-9A-Za-z:]|$)/\1<ipv6>\3/g' \
            -e 's/(^|[^0-9A-Za-z:])(([0-9A-Fa-f]{1,4}:){1,7}|:):([0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){0,6})?(%[0-9A-Za-z_.-]+)?([^0-9A-Za-z:]|$)/\1<ipv6>\7/g' \
            -e 's/(^|[^0-9A-Za-z:])(([0-9A-Fa-f]{1,4}:){1,7}|:):([0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){0,6})?(%[0-9A-Za-z_.-]+)?([^0-9A-Za-z:]|$)/\1<ipv6>\7/g' \
            "${host_sed[@]}" "${user_sed[@]}"
    }

    FAILED_UNITS="$(systemctl list-units --state=failed --no-legend --plain 2>/dev/null \
                   | awk '{print $1}' | head -10 | _scrub_privacy || echo "")"

    MACHINE_ID_FILE="${MACHINE_ID_FILE:-/etc/machine-id}"
    if [[ -r "${MACHINE_ID_FILE}" ]]; then
        HOST_ID="$(printf 'ujust-confirm:%s' "$(cat "${MACHINE_ID_FILE}")" | sha256sum | cut -c1-8)"
    else
        HOST_ID="unknown"
    fi

    # Build the comment
    # $(...) drops trailing newlines, so each appended section starts with two:
    # without a blank line GitHub renders it as another row of the table.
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
            # Scrub home paths, by-id serials, MAC addresses, IPv6, IPv4, local hostname, and username.
            # MAC runs before IPv6 (both use colons); IPv6 needs "::" or all 8
            # groups so clock times like 14:54:30 are left alone.
            _scrub_privacy() {
                local hostname_file="${HOSTNAME_FILE:-/etc/hostname}"
                local local_host local_user
                local_host="$(tr -d '[:space:]' < "${hostname_file}" 2>/dev/null || true)"
                [[ -n "${local_host}" ]] || local_host="$(hostname 2>/dev/null || true)"
                local_user="${USER:-$(id -un 2>/dev/null || true)}"

                local host_sed=() user_sed=()
                if [[ -n "${local_host}" ]]; then
                    local host_re host_esc_re
                    host_re="$(printf '%s' "${local_host}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g')"
                    host_sed=(-e "s/${host_re}/<hostname>/Ig")
                    if [[ "${local_host}" == *-* ]]; then
                        host_esc_re="$(printf '%s' "${local_host}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g; s/-/\\\\x2d/g')"
                        host_sed+=(-e "s/${host_esc_re}/<hostname>/Ig")
                    fi
                fi
                if [[ -n "${local_user}" && "${local_user}" != "root" ]]; then
                    local user_re user_esc_re
                    user_re="$(printf '%s' "${local_user}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g')"
                    user_sed=(-e "s/\\<${user_re}\\>/<user>/g")
                    if [[ "${local_user}" == *-* ]]; then
                        user_esc_re="$(printf '%s' "${local_user}" | sed -E 's/[][\\.*^$+?(){}|\/]/\\&/g; s/-/\\\\x2d/g')"
                        user_sed+=(-e "s/\\<${user_esc_re}\\>/<user>/g")
                    fi
                fi

                sed -E \
                    -e 's#(/var)?/home/[^/[:space:]:;,"'\''()<>]+#\1/home/<redacted>#g' \
                    -e 's#\<(by-id/|by\\{1,2}x2did-)[^][:space:]"'\''`()[{}<>,;/]+(\.(service|socket|target|mount|automount|swap|timer|path|slice|scope|device))#\1<serial>\2#g' \
                    -e 's#\<(by-id/|by\\{1,2}x2did-)[^][:space:]"'\''`()[{}<>,;/]+#\1<serial>#g' \
                    -e 's/[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/<ip>/g' \
                    -e 's/\<((en|wl|ww)x[0-9A-Fa-f]{12}|dev(_[0-9A-Fa-f]{2}){6})\>/<mac>/g' \
                    -e 's/(^|[^0-9A-Fa-f:])([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}([^0-9A-Fa-f:]|$)/\1<mac>\3/g' \
                    -e 's/(^|[^0-9A-Fa-f:])([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}([^0-9A-Fa-f:]|$)/\1<mac>\3/g' \
                    -e 's/(^|[^0-9A-Za-z:])([0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}([^0-9A-Za-z:]|$)/\1<ipv6>\3/g' \
                    -e 's/(^|[^0-9A-Za-z:])([0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}([^0-9A-Za-z:]|$)/\1<ipv6>\3/g' \
                    -e 's/(^|[^0-9A-Za-z:])(([0-9A-Fa-f]{1,4}:){1,7}|:):([0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){0,6})?(%[0-9A-Za-z_.-]+)?([^0-9A-Za-z:]|$)/\1<ipv6>\7/g' \
                    -e 's/(^|[^0-9A-Za-z:])(([0-9A-Fa-f]{1,4}:){1,7}|:):([0-9A-Fa-f]{1,4}(:[0-9A-Fa-f]{1,4}){0,6})?(%[0-9A-Za-z_.-]+)?([^0-9A-Za-z:]|$)/\1<ipv6>\7/g' \
                    "${host_sed[@]}" "${user_sed[@]}"
            }
            JOURNAL_SNIPPET="$(journalctl --no-pager -b -n 50 --priority=err..emerg 2>/dev/null \
                | _scrub_privacy || echo "")"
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
