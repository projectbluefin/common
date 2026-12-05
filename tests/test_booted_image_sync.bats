#!/usr/bin/env bats
# Tests for /usr/libexec/ublue-booted-image-sync and ublue-booted-image.service.

setup() {
    SYNC_SCRIPT="${BATS_TEST_DIRNAME}/../system_files/shared/usr/libexec/ublue-booted-image-sync"
    UNIT_FILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/ublue-booted-image.service"
    PRESET_FILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system-preset/04-ublue-booted-image.preset"
    WANTS_LINK="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/multi-user.target.wants/ublue-booted-image.service"
    WORKDIR="$(mktemp -d)"
    MOCK_BIN="${WORKDIR}/bin"
    mkdir -p "${MOCK_BIN}"

    export SYNC_SCRIPT UNIT_FILE PRESET_FILE WANTS_LINK WORKDIR MOCK_BIN
    export IMAGE_INFO_FILE="${WORKDIR}/baked-image-info.json"
    export UBLUE_BOOTED_IMAGE_STATE_DIR="${WORKDIR}/run/ublue-os"
    export UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER="${WORKDIR}/bind-mount-image-info"

    cat <<'EOF' > "${IMAGE_INFO_FILE}"
{
  "image-name": "dakota",
  "image-flavor": "main",
  "image-vendor": "projectbluefin",
  "image-ref": "ostree-image-signed:docker://ghcr.io/projectbluefin/dakota",
  "image-tag": "latest"
}
EOF

    cat <<EOF > "${MOCK_BIN}/mountpoint"
#!/usr/bin/bash
exit "\${MOCK_MOUNTPOINT_EXIT:-1}"
EOF
    cat <<EOF > "${MOCK_BIN}/mount"
#!/usr/bin/bash
printf '%s\n' "\$*" >> "${WORKDIR}/mount.log"
exit 0
EOF
    chmod +x "${MOCK_BIN}/mountpoint" "${MOCK_BIN}/mount"
}

teardown() {
    rm -rf "${WORKDIR}"
}

mock_bootc_json() {
    printf '#!/usr/bin/bash\n[[ "$1" == "status" && "$2" == "--json" ]] || exit 1\nprintf "%%s" %q\n' "$1" \
        > "${MOCK_BIN}/bootc"
    chmod +x "${MOCK_BIN}/bootc"
}

mock_bootc_fails() {
    printf '#!/usr/bin/bash\nexit 1\n' > "${MOCK_BIN}/bootc"
    chmod +x "${MOCK_BIN}/bootc"
}

run_sync() {
    run env PATH="${MOCK_BIN}:${PATH}" "${SYNC_SCRIPT}"
}

@test "booted-image-sync: writes booted-image snapshot without bind-mounting when marker is absent" {
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/bluefin:stable","transport":"registry","signature":{"ostreeRemote":"bluefin"}}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(cat "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image")" = "ghcr.io/projectbluefin/bluefin:stable" ]
    [ "$(stat -c '%a' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image")" = "644" ]
    [ ! -e "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json" ]
    [ ! -e "${WORKDIR}/mount.log" ]
}

@test "booted-image-sync: writes and bind-mounts image-info.json when opt-in marker is present" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/dakota:testing","transport":"registry","signature":{"containerPolicy":{}}}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(cat "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image")" = "ghcr.io/projectbluefin/dakota:testing" ]
    [ -f "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json" ]
    [ "$(stat -c '%a' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "644" ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "testing" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "ostree-image-signed:docker://ghcr.io/projectbluefin/dakota" ]
    [ "$(jq -r '."image-name"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "dakota" ]
    [ "$(jq -r '."image-flavor"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "main" ]
    [ "$(cat "${WORKDIR}/mount.log")" = "--bind ${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json ${IMAGE_INFO_FILE}" ]
}

@test "booted-image-sync: insecure registry signature uses ostree-unverified-registry prefix" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/dakota:stable","transport":"registry","signature":"insecure"}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "stable" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "ostree-unverified-registry:ghcr.io/projectbluefin/dakota" ]
}

@test "booted-image-sync: non-registry transport preserves transport prefix" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"localhost/dakota:dev","transport":"containers-storage"}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "dev" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "containers-storage:localhost/dakota" ]
}

@test "booted-image-sync: registry port is not mistaken for tag and untagged ref defaults to latest" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"localhost:5000/projectbluefin/dakota","transport":"registry","signature":"insecure"}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "latest" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "ostree-unverified-registry:localhost:5000/projectbluefin/dakota" ]
}

@test "booted-image-sync: registry port with explicit tag splits only the final tag" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"localhost:5000/projectbluefin/dakota:testing","transport":"registry","signature":"insecure"}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "testing" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "ostree-unverified-registry:localhost:5000/projectbluefin/dakota" ]
}

@test "booted-image-sync: digest-pinned ref sets empty tag and strips digest from image-ref" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/dakota@sha256:deadbeef","transport":"registry","signature":{"containerPolicy":{}}}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(jq -r '."image-tag"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "" ]
    [ "$(jq -r '."image-ref"' "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json")" = "ostree-image-signed:docker://ghcr.io/projectbluefin/dakota" ]
}

@test "booted-image-sync: re-run skips mount when image-info.json is already a mountpoint" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/dakota:testing","transport":"registry","signature":{"containerPolicy":{}}}}}}}'
    MOCK_MOUNTPOINT_EXIT=0 run_sync
    [ "$status" -eq 0 ]
    [ -f "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json" ]
    [ ! -e "${WORKDIR}/mount.log" ]
}

@test "booted-image-sync: missing baked image-info.json still writes booted-image and exits 0" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    rm -f "${IMAGE_INFO_FILE}"
    mock_bootc_json '{"status":{"booted":{"image":{"image":{"image":"ghcr.io/projectbluefin/dakota:testing"}}}}}'
    run_sync
    [ "$status" -eq 0 ]
    [ "$(cat "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image")" = "ghcr.io/projectbluefin/dakota:testing" ]
    [ ! -e "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json" ]
    [ ! -e "${WORKDIR}/mount.log" ]
}

@test "booted-image-sync: no booted image leaves no state files and exits 0" {
    touch "${UBLUE_IMAGE_INFO_BIND_MOUNT_MARKER}"
    mock_bootc_json '{"status":{"booted":null}}'
    run_sync
    [ "$status" -eq 0 ]
    [[ "$output" == *"no booted bootc image found"* ]]
    [ ! -e "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image" ]
    [ ! -e "${UBLUE_BOOTED_IMAGE_STATE_DIR}/image-info.json" ]
    [ ! -e "${WORKDIR}/mount.log" ]
}

@test "booted-image-sync: fails non-zero when bootc status fails" {
    mock_bootc_fails
    run_sync
    [ "$status" -ne 0 ]
    [ ! -e "${UBLUE_BOOTED_IMAGE_STATE_DIR}/booted-image" ]
}

@test "booted-image-sync: unit, preset, and wants symlink are wired consistently" {
    [ -x "${SYNC_SCRIPT}" ]
    grep -qx 'ConditionPathExists=/usr/bin/bootc' "${UNIT_FILE}"
    grep -qx 'After=local-fs.target' "${UNIT_FILE}"
    grep -qx 'Before=systemd-user-sessions.service' "${UNIT_FILE}"
    grep -qx 'Type=oneshot' "${UNIT_FILE}"
    grep -qx 'RemainAfterExit=yes' "${UNIT_FILE}"
    grep -qx 'ExecStart=/usr/libexec/ublue-booted-image-sync' "${UNIT_FILE}"
    grep -qx 'WantedBy=multi-user.target' "${UNIT_FILE}"
    grep -qx 'enable ublue-booted-image.service' "${PRESET_FILE}"
    [ -L "${WANTS_LINK}" ]
    [ "$(readlink "${WANTS_LINK}")" = "../ublue-booted-image.service" ]
}
