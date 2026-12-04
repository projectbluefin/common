#!/usr/bin/env bats
# Tests for system_files/shared/usr/share/ublue-os/just/shared.just
#
# Covers toggle-tpm2 (LUKS TPM2 auto-unlock toggle).
SHARED_JUST="${BATS_TEST_DIRNAME}/../system_files/shared/usr/share/ublue-os/just/shared.just"
WORKDIR=""

# Extract a shebang recipe body from shared.just and dedent it by four spaces.
_extract_recipe() {
    awk -v name="$1" '
        $0 == name ":" { in_recipe = 1; next }
        in_recipe && $0 ~ /^[^[:space:]]/ { exit }
        in_recipe && $0 ~ /^    / { sub(/^    /, ""); print }
        in_recipe && $0 == "" { print }
    ' "${SHARED_JUST}"
}

    SHARED_JUST="${BATS_TEST_DIRNAME}/../system_files/shared/usr/share/ublue-os/just/shared.just"
    [ -f "${SHARED_JUST}" ]

teardown() {
    rm -rf "${WORKDIR}"
}

@test "toggle-tpm2: invokes the absolute luks-tpm2-autounlock path" {
    run grep -A2 '^toggle-tpm2:' "${SHARED_JUST}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"/usr/bin/luks-tpm2-autounlock"* ]]
}

@test "shared.just: recipes are grouped under System" {
    [ "$(grep -c "^\[group('System')\]" "${SHARED_JUST}")" -eq 1 ]
}

@test "contribute: drops GH_TOKEN and warns when gh is unavailable" {
    rm -f "${WORKDIR}/bin/gh"
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"
    # Restrict PATH to the stub dir so a host /usr/bin/gh (present on CI
    # runners) cannot satisfy the check; link the two tools the recipe calls.
    ln -s "$(command -v sha256sum)" "${WORKDIR}/bin/sha256sum"
    ln -s "$(command -v cut)" "${WORKDIR}/bin/cut"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"brew install gh"* ]]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
    [[ "${output}" == *"podman-env GH_TOKEN="$'\n'* || "${output}" == *"podman-env GH_TOKEN=" ]]
}

@test "contribute: drops GITHUB_TOKEN when gh is unavailable" {
    rm -f "${WORKDIR}/bin/gh"
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"
    ln -s "$(command -v sha256sum)" "${WORKDIR}/bin/sha256sum"
    ln -s "$(command -v cut)" "${WORKDIR}/bin/cut"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        GITHUB_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
}

@test "contribute: drops GH_TOKEN and warns for images outside ghcr.io/projectbluefin/*" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        HIVE_CONTRIBUTE_IMAGE="ghcr.io/example/contribute:latest" \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"outside ghcr.io/projectbluefin/*"* ]]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    run grep -F -- "gh attestation verify" "${WORKDIR}/calls.log"
    [ "${status}" -ne 0 ]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
}

@test "contribute: drops gh-resolved token for images outside ghcr.io/projectbluefin/*" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        HIVE_CONTRIBUTE_IMAGE="ghcr.io/example/contribute:latest" \
        GH_STUB_TOKEN="stub-token-value" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"stub-token-value"* ]]
}

@test "contribute: HIVE_CONTRIBUTE_NO_VERIFY=1 skips verification and drops GH_TOKEN by default" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        GH_ATTEST_FAIL=1 \
        HIVE_CONTRIBUTE_NO_VERIFY=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"HIVE_CONTRIBUTE_NO_VERIFY=1"* ]]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    run grep -F -- "gh attestation verify" "${WORKDIR}/calls.log"
    [ "${status}" -ne 0 ]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
}

@test "contribute: HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 forwards GH_TOKEN with HIVE_CONTRIBUTE_NO_VERIFY=1" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        GH_ATTEST_FAIL=1 \
        HIVE_CONTRIBUTE_NO_VERIFY=1 \
        HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1"* ]]
    run grep -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"--env GH_TOKEN "* ]]
    [[ "${output}" != *"env-secret-token"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"podman-env GH_TOKEN=env-secret-token"* ]]
}

@test "contribute: HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 cannot bypass failed provenance verification" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        GH_ATTEST_FAIL=1 \
        HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 1 ]
    [[ "${output}" == *"refusing to launch"* ]]
    run grep -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -ne 0 ]
}

@test "contribute: HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 alone still drops GH_TOKEN when gh is unavailable" {
    rm -f "${WORKDIR}/bin/gh"
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"
    ln -s "$(command -v sha256sum)" "${WORKDIR}/bin/sha256sum"
    ln -s "$(command -v cut)" "${WORKDIR}/bin/cut"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    [[ "${output}" == *"HIVE_CONTRIBUTE_NO_VERIFY=1"* ]]
    [[ "${output}" == *"HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
}

@test "contribute: HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 alone still drops GH_TOKEN for non-projectbluefin images" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        HIVE_CONTRIBUTE_IMAGE="ghcr.io/example/contribute:latest" \
        HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"not forwarding GH_TOKEN"* ]]
    [[ "${output}" == *"HIVE_CONTRIBUTE_NO_VERIFY=1"* ]]
    [[ "${output}" == *"HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"--env GH_TOKEN"* ]]
    [[ "${output}" != *"env-secret-token"* ]]
}

@test "contribute: HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 with HIVE_CONTRIBUTE_NO_VERIFY=1 forwards GH_TOKEN for non-projectbluefin images" {
    mkdir -p "${WORKDIR}/home/.config/hive"
    : > "${WORKDIR}/home/.config/hive/contributor.env"

    run /usr/bin/env -i \
        PATH="${WORKDIR}/bin:/usr/bin:/bin" \
        HOME="${WORKDIR}/home" \
        CALLS="${WORKDIR}/calls.log" \
        HIVE_CONTRIBUTE_IMAGE="ghcr.io/example/contribute:latest" \
        HIVE_CONTRIBUTE_NO_VERIFY=1 \
        HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 \
        GH_TOKEN="env-secret-token" \
        /usr/bin/bash "${WORKDIR}/contribute.sh"

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1"* ]]
    run grep -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"--env GH_TOKEN "* ]]
    [[ "${output}" != *"env-secret-token"* ]]
    run grep -A1 -F -- "podman run" "${WORKDIR}/calls.log"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"podman-env GH_TOKEN=env-secret-token"* ]]
}
