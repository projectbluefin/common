#!/usr/bin/env bats
# Regression coverage for distro recipe precedence in the shipped ujust entry file.

JUST_DIR="$BATS_TEST_DIRNAME/../system_files/shared/usr/share/ublue-os/just"
WORKDIR=""

setup() {
    WORKDIR="$(mktemp -d)"
    # Point the shipped files' absolute imports at a scratch directory.
    for f in 00-entry.just 00-common.just; do
        sed "s#/usr/share/ublue-os/just#${WORKDIR}#g" "${JUST_DIR}/${f}" > "${WORKDIR}/${f}"
    done
    printf 'shared-command:\n    @echo common\n' > "${WORKDIR}/shared.just"
}

teardown() {
    rm -rf "${WORKDIR}"
}

@test "distro recipes override common recipes through the entry import" {
    printf 'shared-command:\n    @echo distro\n' > "${WORKDIR}/90-distro.just"

    run just --justfile "${WORKDIR}/00-entry.just" shared-command

    [ "${status}" -eq 0 ]
    [ "${output}" = "distro" ]
}

@test "common recipes run when no distro file exists" {
    run just --justfile "${WORKDIR}/00-entry.just" shared-command

    [ "${status}" -eq 0 ]
    [ "${output}" = "common" ]
}

@test "bare invocation resolves to the default recipe" {
    run just --justfile "${WORKDIR}/00-entry.just" --dry-run

    [ "${status}" -eq 0 ]
    [[ "${output}" == *"community-aliases-and-workarounds"* ]]
}
