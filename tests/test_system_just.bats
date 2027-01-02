#!/usr/bin/env bats
# Tests for system.just recipes: toggle-vms, check-sb-key
# Each recipe body is extracted out of the justfile into a standalone bash
# script, then run against mocked jq/gum/pkexec/bootc/flatpak/brew/just so the
# channel-mapping and confirmation logic can be exercised without touching the
# host.

SYSTEM_JUST="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/share/ublue-os/just/system.just"
WORKDIR=""
MOCKDIR=""
COMMAND_LOG=""

_extract_recipe() {
    local recipe="$1" out_file="$2"
    awk -v recipe="$recipe" '
        $0 ~ ("^" recipe "([[:space:]$].*)?:$") { in_recipe=1; next }
        in_recipe && /^    #!\/usr\/bin\/(env )?bash/ { found=1; next }
        found && /^[^[:space:]]/ { exit }
        found { sub(/^    /, ""); print }
    ' "${SYSTEM_JUST}" \
        | sed -e 's|{{ justfile() }}|${JUSTFILE_PATH}|g' \
              -e 's|{{ issue_number }}|${ISSUE_NUMBER:-531}|g' > "${out_file}"
    chmod +x "${out_file}"
    # Guard against a recipe rename silently producing an empty test subject.
    [ -s "${out_file}" ]
}

_write_mock() {
    local name="$1"
    cat > "${MOCKDIR}/${name}"
    chmod +x "${MOCKDIR}/${name}"
}

_write_image_info() {
    local tag="$1" ref="$2"
    printf '{"image-tag":"%s","image-ref":"%s"}\n' "${tag}" "${ref}" \
        > "${WORKDIR}/image-info.json"
}

setup() {
    WORKDIR="${BATS_TEST_DIRNAME}/.test-system-just-${BATS_TEST_NUMBER}-$$"
    rm -rf "${WORKDIR}"
    MOCKDIR="${WORKDIR}/bin"
    COMMAND_LOG="${WORKDIR}/commands.log"
    mkdir -p "${MOCKDIR}"
    : > "${COMMAND_LOG}"

    _extract_recipe "toggle-vms" "${WORKDIR}/toggle-vms.sh"

    # jq -r '."image-tag"' < file — read the field the recipe asks for.
    _write_mock "jq" <<'MOCK'
#!/bin/bash
field="${2//[\".]/}"
python3 -c "import json,sys; print(json.load(sys.stdin).get('${field}',''))"
MOCK

    # gum confirm honours MOCK_CONFIRM (0 = yes, 1 = no).
    _write_mock "gum" <<'MOCK'
#!/bin/bash
echo "gum $*" >> "${COMMAND_LOG}"
[ "$1" = "confirm" ] && exit "${MOCK_CONFIRM:-0}"
exit 0
MOCK

    for cmd in pkexec bootc brew just; do
        _write_mock "${cmd}" <<MOCK
#!/bin/bash
echo "${cmd} \$*" >> "\${COMMAND_LOG}"
exit 0
MOCK
    done

    # skopeo list-tags emits a JSON tag list from MOCK_TAGS (a JSON array body)
    # and nothing otherwise, so the absent-target guard stays inert unless a
    # test opts in by setting MOCK_TAGS.
    _write_mock "skopeo" <<'MOCK'
#!/bin/bash
echo "skopeo $*" >> "${COMMAND_LOG}"
[ "${1}" = "list-tags" ] && [ -n "${MOCK_TAGS:-}" ] && printf '{"Repository":"img","Tags":[%s]}\n' "${MOCK_TAGS}"
exit 0
MOCK

    # flatpak list emits the VM stack only when MOCK_VMS_INSTALLED=1.
    _write_mock "flatpak" <<'MOCK'
#!/bin/bash
echo "flatpak $*" >> "${COMMAND_LOG}"
if [ "$1" = "list" ]; then
    [ "${MOCK_VMS_INSTALLED:-0}" = "1" ] && echo "org.virt_manager.virt-manager"
fi
[ "$1" = "uninstall" ] && exit "${MOCK_UNINSTALL_RC:-0}"
exit 0
MOCK

    export COMMAND_LOG
    export IMAGE_INFO_FILE="${WORKDIR}/image-info.json"
    export JUSTFILE_PATH="${SYSTEM_JUST}"
    export HOME="${WORKDIR}/home"
    mkdir -p "${HOME}/.config/libvirt"
    : > "${HOME}/.config/libvirt/libvirt.conf"
    # A minimal PATH keeps a real bctl/flatpak on the runner from leaking in.
    export PATH="${MOCKDIR}:/usr/bin:/bin"
}

teardown() {
    rm -rf "${WORKDIR}"
}

_run_recipe() {
    local script="$1"
    shift
    run env PATH="${PATH}" COMMAND_LOG="${COMMAND_LOG}" \
        IMAGE_INFO_FILE="${IMAGE_INFO_FILE}" JUSTFILE_PATH="${JUSTFILE_PATH}" \
        HOME="${HOME}" "$@" bash "${WORKDIR}/${script}"
}

# --- toggle-vms ----------------------------------------------------------

@test "toggle-vms: installs the stack when virt-manager is absent" {
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=0
    [ "$status" -eq 0 ]
    grep -q "gum confirm Install the VM stack" "${COMMAND_LOG}"
    grep -q "just --justfile .* setup-vms" "${COMMAND_LOG}"
}

@test "toggle-vms: removes the stack when virt-manager is present" {
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=1
    [ "$status" -eq 0 ]
    grep -q "gum confirm Remove the VM stack" "${COMMAND_LOG}"
    grep -q "flatpak uninstall --system --noninteractive org.virt_manager.virt-manager" "${COMMAND_LOG}"
    ! grep -q "setup-vms" "${COMMAND_LOG}"
}

@test "toggle-vms: uninstall also drops the QEMU extension" {
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=1
    grep -q "org.virt_manager.virt_manager.Extension.Qemu" "${COMMAND_LOG}"
}

@test "toggle-vms: declining the install prompt does nothing" {
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=0 MOCK_CONFIRM=1
    [ "$status" -eq 0 ]
    ! grep -q "setup-vms" "${COMMAND_LOG}"
}

@test "toggle-vms: declining the removal prompt keeps the stack" {
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=1 MOCK_CONFIRM=1
    [ "$status" -eq 0 ]
    ! grep -q "flatpak uninstall" "${COMMAND_LOG}"
}

@test "toggle-vms: removal strips the session uri_default from libvirt.conf" {
    printf 'uri_default = "qemu:///session"\nkeep_me = 1\n' \
        > "${HOME}/.config/libvirt/libvirt.conf"
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=1
    [ "$status" -eq 0 ]
    ! grep -q "uri_default" "${HOME}/.config/libvirt/libvirt.conf"
    grep -q "keep_me" "${HOME}/.config/libvirt/libvirt.conf"
}

@test "toggle-vms: failed uninstall exits non-zero and leaves libvirt.conf alone" {
    printf 'uri_default = "qemu:///session"\n' > "${HOME}/.config/libvirt/libvirt.conf"
    _run_recipe "toggle-vms.sh" MOCK_VMS_INSTALLED=1 MOCK_UNINSTALL_RC=1
    [ "$status" -ne 0 ]
    [[ "$output" != *"VM stack removed."* ]]
    grep -q "uri_default" "${HOME}/.config/libvirt/libvirt.conf"
}

# --- check-sb-key --------------------------------------------------------
#
# The recipe reads /sys/firmware/efi and /boot directly. Those roots are
# rewritten to fixture directories, and PATH is limited to the mocks plus
# symlinks to the few real tools the recipe needs, so a mokutil or sbverify
# on the runner cannot leak in.

_setup_sb_key() {
    EFI_ROOT="${WORKDIR}/efi"
    BOOT_ROOT="${WORKDIR}/boot"
    SB_MOCKDIR="${WORKDIR}/sb-bin"
    mkdir -p "${SB_MOCKDIR}" "${BOOT_ROOT}"
    _extract_recipe "check-sb-key" "${WORKDIR}/check-sb-key.raw"
    sed -e 's|/sys/firmware/efi|${EFI_ROOT}|g' \
        -e 's|/boot/|${BOOT_ROOT}/|g' \
        "${WORKDIR}/check-sb-key.raw" > "${WORKDIR}/check-sb-key.sh"
    local tool
    for tool in od awk head; do
        ln -s "$(command -v "${tool}")" "${SB_MOCKDIR}/${tool}"
    done
    cat > "${SB_MOCKDIR}/uname" <<'MOCK'
#!/bin/bash
echo "6.99.0-test.x86_64"
MOCK
    chmod +x "${SB_MOCKDIR}/uname"
}

_add_sb_mock() {
    local name="$1"
    cat > "${SB_MOCKDIR}/${name}"
    chmod +x "${SB_MOCKDIR}/${name}"
}

_mock_mokutil() {
    _add_sb_mock "mokutil" <<'MOCK'
#!/bin/bash
echo "mokutil $*" >> "${COMMAND_LOG}"
case "$1" in
    --sb-state) echo "SecureBoot enabled" ;;
    --list-enrolled) for i in {1..10}; do echo "enrolled-line-${i}"; done ;;
esac
MOCK
}

# Real efivars files carry a 4-byte attribute header before the value byte.
_write_secureboot_var() {
    mkdir -p "${EFI_ROOT}/efivars"
    printf "\\x06\\x00\\x00\\x00\\x$(printf '%02x' "$1")" \
        > "${EFI_ROOT}/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
}

_run_sb_key() {
    run env PATH="${SB_MOCKDIR}" COMMAND_LOG="${COMMAND_LOG}" \
        EFI_ROOT="${EFI_ROOT}" BOOT_ROOT="${BOOT_ROOT}" \
        "${BASH}" "${WORKDIR}/check-sb-key.sh"
}

@test "check-sb-key: a non-EFI system reports that Secure Boot does not apply" {
    _setup_sb_key
    _mock_mokutil
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"Not an EFI system — Secure Boot does not apply."* ]]
    [[ "$output" != *"Machine Owner Key"* ]]
    ! grep -q "mokutil" "${COMMAND_LOG}"
}

@test "check-sb-key: mokutil reports the Secure Boot state when present" {
    _setup_sb_key
    mkdir -p "${EFI_ROOT}"
    _mock_mokutil
    _run_sb_key
    [ "$status" -eq 0 ]
    grep -qx "mokutil --sb-state" "${COMMAND_LOG}"
    [[ "$output" == *"SecureBoot enabled"* ]]
    [[ "$output" != *"mokutil not available"* ]]
}

@test "check-sb-key: enrolled MOK listing is capped at six lines" {
    _setup_sb_key
    mkdir -p "${EFI_ROOT}"
    _mock_mokutil
    _run_sb_key
    [ "$status" -eq 0 ]
    grep -qx "mokutil --list-enrolled" "${COMMAND_LOG}"
    [[ "$output" == *"== Machine Owner Key (MOK) Status =="* ]]
    [[ "$output" == *"enrolled-line-6"* ]]
    [[ "$output" != *"enrolled-line-7"* ]]
}

@test "check-sb-key: without mokutil an EFI var value of 1 reads as enabled" {
    _setup_sb_key
    _write_secureboot_var 1
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"mokutil not available — checking EFI vars..."* ]]
    [[ "$output" == *"SecureBoot is enabled"* ]]
}

@test "check-sb-key: without mokutil an EFI var value of 0 reads as disabled" {
    _setup_sb_key
    _write_secureboot_var 0
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"SecureBoot is disabled"* ]]
    [[ "$output" != *"SecureBoot is enabled"* ]]
}

@test "check-sb-key: without mokutil or the EFI var the state is undetermined" {
    _setup_sb_key
    mkdir -p "${EFI_ROOT}/efivars"
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"Cannot determine Secure Boot status"* ]]
    [[ "$output" != *"SecureBoot is"* ]]
}

@test "check-sb-key: sbverify inspects the running kernel's image" {
    _setup_sb_key
    mkdir -p "${EFI_ROOT}"
    _add_sb_mock "sbverify" <<'MOCK'
#!/bin/bash
echo "sbverify $*" >> "${COMMAND_LOG}"
echo "signature 1"
MOCK
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"6.99.0-test.x86_64"* ]]
    grep -qx "sbverify --list ${BOOT_ROOT}/vmlinuz-6.99.0-test.x86_64" "${COMMAND_LOG}"
    [[ "$output" == *"signature 1"* ]]
}

@test "check-sb-key: without sbverify the kernel signature check is skipped" {
    _setup_sb_key
    mkdir -p "${EFI_ROOT}"
    _run_sb_key
    [ "$status" -eq 0 ]
    [[ "$output" == *"== Kernel Signature =="* ]]
    ! grep -q "sbverify" "${COMMAND_LOG}"
    [[ "$output" != *"sbverify not available"* ]]
}

# --- gated Secure Boot helpers -------------------------------------------

_setup_gated_helpers() {
    _write_mock "sudo" <<'MOCK'
#!/bin/bash
echo "sudo $*" >> "${COMMAND_LOG}"
exec "$@"
MOCK
}

@test "secure-boot-status: dispatches to dakota-secure-boot under sudo when installed" {
    _setup_gated_helpers
    _extract_recipe "secure-boot-status" "${WORKDIR}/secure-boot-status.sh"
    _write_mock "dakota-secure-boot" <<'MOCK'
#!/bin/bash
echo "dakota-secure-boot $*" >> "${COMMAND_LOG}"
MOCK
    _run_recipe "secure-boot-status.sh" \
        DAKOTA_SECURE_BOOT="${MOCKDIR}/dakota-secure-boot" \
        UTAH_SECURE_BOOT="${WORKDIR}/absent-utah"
    [ "$status" -eq 0 ]
    grep -qx "sudo ${MOCKDIR}/dakota-secure-boot status" "${COMMAND_LOG}"
    grep -qx "dakota-secure-boot status" "${COMMAND_LOG}"
}

@test "secure-boot-status: dispatches to utah-secure-boot when dakota helper is absent" {
    _setup_gated_helpers
    _extract_recipe "secure-boot-status" "${WORKDIR}/secure-boot-status.sh"
    _write_mock "utah-secure-boot" <<'MOCK'
#!/bin/bash
echo "utah-secure-boot $*" >> "${COMMAND_LOG}"
MOCK
    _run_recipe "secure-boot-status.sh" \
        DAKOTA_SECURE_BOOT="${WORKDIR}/absent-dakota" \
        UTAH_SECURE_BOOT="${MOCKDIR}/utah-secure-boot"
    [ "$status" -eq 0 ]
    grep -qx "utah-secure-boot status" "${COMMAND_LOG}"
    ! grep -q "^sudo " "${COMMAND_LOG}"
}

@test "secure-boot-status: fails cleanly when no Secure Boot helper is installed" {
    _extract_recipe "secure-boot-status" "${WORKDIR}/secure-boot-status.sh"
    _run_recipe "secure-boot-status.sh" \
        DAKOTA_SECURE_BOOT="${WORKDIR}/absent-dakota" \
        UTAH_SECURE_BOOT="${WORKDIR}/absent-utah"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not ship a Secure Boot helper"* ]]
}

@test "check-anticheat: dispatches check to dakota-secure-boot and anticheat to utah-secure-boot" {
    _extract_recipe "check-anticheat" "${WORKDIR}/check-anticheat.sh"
    _write_mock "dakota-secure-boot" <<'MOCK'
#!/bin/bash
echo "dakota-secure-boot $*" >> "${COMMAND_LOG}"
MOCK
    _write_mock "utah-secure-boot" <<'MOCK'
#!/bin/bash
echo "utah-secure-boot $*" >> "${COMMAND_LOG}"
MOCK

    _run_recipe "check-anticheat.sh" \
        DAKOTA_SECURE_BOOT="${MOCKDIR}/dakota-secure-boot" \
        UTAH_SECURE_BOOT="${WORKDIR}/absent-utah"
    [ "$status" -eq 0 ]
    grep -qx "dakota-secure-boot check" "${COMMAND_LOG}"

    : > "${COMMAND_LOG}"
    _run_recipe "check-anticheat.sh" \
        DAKOTA_SECURE_BOOT="${WORKDIR}/absent-dakota" \
        UTAH_SECURE_BOOT="${MOCKDIR}/utah-secure-boot"
    [ "$status" -eq 0 ]
    grep -qx "utah-secure-boot anticheat" "${COMMAND_LOG}"
}

@test "reseal-tpm-unlock: dispatches to installed helper and fails when absent" {
    _setup_gated_helpers
    _extract_recipe "reseal-tpm-unlock" "${WORKDIR}/reseal-tpm-unlock.sh"
    _write_mock "dakota-secure-boot" <<'MOCK'
#!/bin/bash
echo "dakota-secure-boot $*" >> "${COMMAND_LOG}"
MOCK

    _run_recipe "reseal-tpm-unlock.sh" \
        DAKOTA_SECURE_BOOT="${MOCKDIR}/dakota-secure-boot" \
        UTAH_SECURE_BOOT="${WORKDIR}/absent-utah"
    [ "$status" -eq 0 ]
    grep -qx "sudo ${MOCKDIR}/dakota-secure-boot reseal" "${COMMAND_LOG}"

    _run_recipe "reseal-tpm-unlock.sh" \
        DAKOTA_SECURE_BOOT="${WORKDIR}/absent-dakota" \
        UTAH_SECURE_BOOT="${WORKDIR}/absent-utah"
    [ "$status" -eq 1 ]
    [[ "$output" == *"does not ship a Secure Boot helper"* ]]
}

# --- confirm / verify ----------------------------------------------------

_setup_issue_mocks() {
    # Replace the simplified jq mock with a jq-compatible python3 shim so
    # real jq expressions (.["image-name"] // empty, .status.booted...) work.
    if command -v /usr/bin/jq >/dev/null 2>&1; then
        ln -sf /usr/bin/jq "${MOCKDIR}/jq"
    else
        _write_mock "jq" <<'MOCK'
#!/usr/bin/env python3
import json, sys
expr = sys.argv[-1]
data = json.load(sys.stdin)
if 'image-name' in expr:
    val = data.get('image-name') or ''
elif 'image-tag' in expr:
    val = data.get('image-tag') or ''
elif 'image.image.image' in expr:
    val = data.get('status', {}).get('booted', {}).get('image', {}).get('image', {}).get('image') or 'unknown'
elif 'imageDigest' in expr:
    val = data.get('status', {}).get('booted', {}).get('imageDigest') or 'unknown'
else:
    val = ''
print(val)
MOCK
    fi
    _write_mock "sudo" <<'MOCK'
#!/bin/bash
exec "$@"
MOCK
    _write_mock "xdg-open" <<'MOCK'
#!/bin/bash
echo "xdg-open $*" >> "${COMMAND_LOG}"
MOCK
    _write_mock "gum" <<'MOCK'
#!/bin/bash
echo "gum $*" >> "${COMMAND_LOG}"
case "$1" in
    choose) printf '%s\n' "${MOCK_CHOOSE:-Bug report}" ;;
    confirm) exit "${MOCK_CONFIRM:-0}" ;;
esac
MOCK
    _write_mock "gh" <<'MOCK'
#!/bin/bash
echo "gh $*" >> "${COMMAND_LOG}"
case "$1 $2" in
    "auth status") exit "${MOCK_GH_AUTH:-0}" ;;
    "issue view") printf '%s\n' "${MOCK_ISSUE_VIEW:-}" ;;
    "issue comment") exit 0 ;;
esac
MOCK
    _write_mock "bootc" <<'MOCK'
#!/bin/bash
printf '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/utah:stable"}},"imageDigest":"sha256:abc123"}}}\n'
MOCK
    _write_mock "systemctl" <<'MOCK'
#!/bin/bash
exit 0
MOCK
    _write_mock "journalctl" <<'MOCK'
#!/bin/bash
printf 'error line from /home/alice/file 192.168.1.5\n'
MOCK
    export UBLUE_IMAGE_REPO_BIN="${BATS_TEST_DIRNAME}/../system_files/shared/usr/libexec/ublue-image-repo"
}

@test "confirm: posts confirmation comment to the resolved repository" {
    _setup_issue_mocks
    _extract_recipe "confirm" "${WORKDIR}/confirm.sh"
    printf '{"image-name":"utah","image-tag":"stable"}\n' > "${IMAGE_INFO_FILE}"
    printf 'test-machine-id\n' > "${WORKDIR}/machine-id"

    _run_recipe "confirm.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/machine-id" \
        ISSUE_NUMBER=777
    [ "$status" -eq 0 ]
    grep -q "gh issue comment 777 --repo projectbluefin/utah" "${COMMAND_LOG}"
}

@test "confirm: failed units and footer are separate from the table" {
    _setup_issue_mocks
    _write_mock "systemctl" <<'MOCK'
#!/bin/bash
echo "broken.service loaded failed failed Broken"
MOCK
    _extract_recipe "confirm" "${WORKDIR}/confirm.sh"
    printf '{"image-name":"utah","image-tag":"stable"}\n' > "${IMAGE_INFO_FILE}"

    _run_recipe "confirm.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/no-machine-id" \
        ISSUE_NUMBER=777
    [ "$status" -eq 0 ]
    # A Markdown table only ends at a blank line.
    [[ "$output" == *$'| Device ID | `unknown` |\n\n**Failed units:** broken.service\n\n_Submitted via `ujust confirm 777`_'* ]]
}

@test "verify: footer is separate from the table and from the journal block" {
    _setup_issue_mocks
    _extract_recipe "verify" "${WORKDIR}/verify.sh"
    printf '{"image-name":"utah","image-tag":"stable"}\n' > "${IMAGE_INFO_FILE}"

    _run_recipe "verify.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/no-machine-id" \
        ISSUE_NUMBER=888 \
        MOCK_CHOOSE="✅ Fixed" \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    [[ "$output" == *$'| Device ID | `unknown` |\n\n_Submitted via `ujust verify 888`_'* ]]

    _run_recipe "verify.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/no-machine-id" \
        ISSUE_NUMBER=888 \
        MOCK_CHOOSE="❌ Still broken" \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    [[ "$output" == *$'</details>\n\n_Submitted via `ujust verify 888`_'* ]]
}

@test "verify: posts verification comment with redacted journal to resolved repository" {
    _setup_issue_mocks
    _extract_recipe "verify" "${WORKDIR}/verify.sh"
    printf '{"image-name":"dakota-nvidia","image-tag":"testing"}\n' > "${IMAGE_INFO_FILE}"
    printf 'test-machine-id\n' > "${WORKDIR}/machine-id"

    _run_recipe "verify.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/machine-id" \
        ISSUE_NUMBER=888 \
        MOCK_CHOOSE="❌ Still broken" \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    grep -q "gh issue comment 888 --repo projectbluefin/dakota" "${COMMAND_LOG}"
    [[ "$output" == *"/home/<redacted>/file <ip>"* ]]
}

@test "verify: journal scrub removes hostname, IPv6 and MAC addresses" {
    _setup_issue_mocks
    _write_mock "journalctl" <<'MOCK'
#!/bin/bash
printf '%s\n' 'Dec 16 14:54:30 myhost-01 NM: link aa:bb:cc:dd:ee:ff addr fe80::1a2b:3c4d:5e6f:7a8b%eth0 and 2001:db8:0:0:0:0:0:1 and ::1 host MyHost-01 ip 10.0.0.2 peers 11:22:33:44:55:66 99:88:77:66:55:44 dns fe80::2 2001:db8::5 mapped ::ffff:192.168.1.20 end'
MOCK
    _extract_recipe "verify" "${WORKDIR}/verify.sh"
    printf '{"image-name":"dakota","image-tag":"testing"}\n' > "${IMAGE_INFO_FILE}"
    printf 'test-machine-id\n' > "${WORKDIR}/machine-id"
    printf 'myhost-01\n' > "${WORKDIR}/hostname"

    _run_recipe "verify.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/machine-id" \
        HOSTNAME_FILE="${WORKDIR}/hostname" \
        ISSUE_NUMBER=889 \
        MOCK_CHOOSE="❌ Still broken" \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    [[ "$output" != *"myhost-01"* ]]
    [[ "$output" != *"MyHost-01"* ]]
    [[ "$output" != *"aa:bb:cc"* ]]
    [[ "$output" != *"fe80"* ]]
    [[ "$output" != *"2001:db8"* ]]
    [[ "$output" != *"10.0.0.2"* ]]
    [[ "$output" != *"99:88:77"* ]]
    [[ "$output" != *"2001:db8::5"* ]]
    [[ "$output" != *"192.168"* ]]
    [[ "$output" == *"<hostname>"* && "$output" == *"<mac>"* && "$output" == *"<ipv6>"* ]]
    [[ "$output" == *"14:54:30"* ]]
}

@test "confirm: privacy gate scrubs username, hostname, serial, MAC, and IP from failed units" {
    _setup_issue_mocks
    _write_mock "systemctl" <<'MOCK'
#!/bin/bash
printf '%s\n' \
    'home-alice-smith-Private.mount loaded failed failed' \
    'var-home-alice\x2dsmith-vault.mount loaded failed failed' \
    'myhost-01-backup.service loaded failed failed' \
    'app-myhost\x2d01.scope loaded failed failed' \
    'dev-disk-by\x2did-nvme\x2dExampleDisk_1TB_S4SERIAL0001.device loaded failed failed' \
    'sys-subsystem-net-devices-enx02005e102030.device loaded failed failed' \
    'sshd@7-198.51.100.42:22-198.51.100.99:54321.service loaded failed failed' \
    'rpc-statd.service loaded failed failed'
MOCK
    _extract_recipe "confirm" "${WORKDIR}/confirm.sh"
    printf '{"image-name":"utah","image-tag":"stable"}\n' > "${IMAGE_INFO_FILE}"
    printf 'test-machine-id\n' > "${WORKDIR}/machine-id"
    printf 'myhost-01\n' > "${WORKDIR}/hostname"

    _run_recipe "confirm.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/machine-id" \
        HOSTNAME_FILE="${WORKDIR}/hostname" \
        USER="alice-smith" \
        ISSUE_NUMBER=890 \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    posted="$(cat "${COMMAND_LOG}")"
    for secret in alice smith myhost S4SERIAL0001 02005e102030 198.51.100.42 198.51.100.99; do
        [[ "$output" != *"$secret"* ]]
        [[ "$posted" != *"$secret"* ]]
    done
    [[ "$output" == *"rpc-statd.service"* ]]
}

@test "verify: privacy gate scrubs home paths without trailing slash, username, hostname, serial, MAC, and IPs" {
    _setup_issue_mocks
    _write_mock "journalctl" <<'MOCK'
#!/bin/bash
printf '%s\n' \
    'cannot open /home/bob/.config/x' \
    'cannot chdir to /home/bob: No such file' \
    'HOME=/var/home/bob' \
    'authentication failure; user=alice-smith' \
    'unit var-home-alice\x2dsmith-vault.mount failed on myhost-01 (app-myhost\x2d01.scope)' \
    '/dev/disk/by-id/nvme-ExampleDisk_1TB_S4SERIAL0001-part1 wlx02005e102030 198.51.100.42 2001:db8:cafe::42 at 14:54:30'
MOCK
    _extract_recipe "verify" "${WORKDIR}/verify.sh"
    printf '{"image-name":"dakota","image-tag":"testing"}\n' > "${IMAGE_INFO_FILE}"
    printf 'test-machine-id\n' > "${WORKDIR}/machine-id"
    printf 'myhost-01\n' > "${WORKDIR}/hostname"

    _run_recipe "verify.sh" \
        UBLUE_IMAGE_REPO_BIN="${UBLUE_IMAGE_REPO_BIN}" \
        MACHINE_ID_FILE="${WORKDIR}/machine-id" \
        HOSTNAME_FILE="${WORKDIR}/hostname" \
        USER="alice-smith" \
        ISSUE_NUMBER=891 \
        MOCK_CHOOSE="❌ Still broken" \
        MOCK_CONFIRM=0
    [ "$status" -eq 0 ]
    posted="$(cat "${COMMAND_LOG}")"
    for secret in bob alice smith myhost S4SERIAL0001 02005e102030 198.51.100.42 2001:db8:cafe; do
        [[ "$output" != *"$secret"* ]]
        [[ "$posted" != *"$secret"* ]]
    done
    [[ "$output" == *"/home/<redacted>/.config/x"* ]]
    [[ "$output" == *"/home/<redacted>: No such file"* ]]
    [[ "$output" == *"HOME=/var/home/<redacted>"* ]]
    [[ "$output" == *"14:54:30"* ]]
}
