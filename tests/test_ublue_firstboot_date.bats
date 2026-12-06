#!/usr/bin/env bats
# Tests for /usr/bin/ublue-firstboot-date and its systemd wiring.
#
# The writer records /var/lib/ublue-os/install-date once the clock is
# synchronized; fastfetch.jsonc reads that record for its "Forged on" line.
# UBLUE_FIRSTBOOT_DATE_RECORD redirects the record into a temp dir so the
# tests never touch the real path.
#
# Run: bats tests/test_ublue_firstboot_date.bats

SCRIPT_UNDER_TEST="${BATS_TEST_DIRNAME}/../system_files/shared/usr/bin/ublue-firstboot-date"
UNIT_FILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/ublue-firstboot-date.service"
PATH_UNIT_FILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/ublue-firstboot-date.path"
PRESET_FILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system-preset/05-ublue-firstboot-date.preset"
WANTS_LINK="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/multi-user.target.wants/ublue-firstboot-date.path"
WORKDIR=""

setup() {
    WORKDIR="$(mktemp -d)"
    RECORD="${WORKDIR}/var/lib/ublue-os/install-date"
    export UBLUE_FIRSTBOOT_DATE_RECORD="${RECORD}"
}

teardown() {
    rm -rf "${WORKDIR}"
}

run_writer() {
    run /usr/bin/bash "${SCRIPT_UNDER_TEST}"
}

@test "ublue-firstboot-date: writes today's date when no record exists" {
    run_writer
    [ "${status}" -eq 0 ]
    [ "$(cat "${RECORD}")" = "$(date +%Y-%m-%d)" ]
}

@test "ublue-firstboot-date: creates the record directory with mode 0755" {
    run_writer
    [ "$(stat -c %a "${RECORD%/*}")" = "755" ]
}

@test "ublue-firstboot-date: leaves a sane record untouched" {
    mkdir -p "${RECORD%/*}"
    printf '2026-01-02\n' >"${RECORD}"
    run_writer
    [ "${status}" -eq 0 ]
    [ "$(cat "${RECORD}")" = "2026-01-02" ]
}

@test "ublue-firstboot-date: replaces a 2011 build-epoch record with today" {
    mkdir -p "${RECORD%/*}"
    printf '2011-11-11\n' >"${RECORD}"
    run_writer
    [ "${status}" -eq 0 ]
    [ "${output}" = "replacing install date 2011-11-11 written before the clock was set" ]
    [ "$(cat "${RECORD}")" = "$(date +%Y-%m-%d)" ]
}

@test "ublue-firstboot-date: rewrites an empty record file" {
    mkdir -p "${RECORD%/*}"
    : >"${RECORD}"
    run_writer
    [ "${status}" -eq 0 ]
    [ "$(cat "${RECORD}")" = "$(date +%Y-%m-%d)" ]
}

@test "ublue-firstboot-date: does not leave a .tmp file behind" {
    run_writer
    [ ! -e "${RECORD}.tmp" ]
}

@test "ublue-firstboot-date: service unit runs the writer once, stays active" {
    [ -f "${UNIT_FILE}" ]
    grep -q '^Type=oneshot$' "${UNIT_FILE}"
    grep -q '^ExecStart=/usr/bin/ublue-firstboot-date$' "${UNIT_FILE}"
    grep -q '^RemainAfterExit=yes$' "${UNIT_FILE}"
    grep -q '^After=local-fs.target$' "${UNIT_FILE}"
}

@test "ublue-firstboot-date: path unit fires only on a synchronized clock" {
    [ -f "${PATH_UNIT_FILE}" ]
    grep -q '^PathExists=/run/systemd/timesync/synchronized$' "${PATH_UNIT_FILE}"
    grep -q '^WantedBy=multi-user.target$' "${PATH_UNIT_FILE}"
}

@test "ublue-firstboot-date: preset and wants link enable the path unit" {
    [ -f "${PRESET_FILE}" ]
    grep -q '^enable ublue-firstboot-date.path$' "${PRESET_FILE}"
    [ -L "${WANTS_LINK}" ]
    [ "$(readlink "${WANTS_LINK}")" = "../ublue-firstboot-date.path" ]
}
