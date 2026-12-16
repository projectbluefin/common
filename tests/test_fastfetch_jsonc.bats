#!/usr/bin/env bats
# Tests for the shell commands embedded in fastfetch.jsonc: the "Forged on"
# line and the two weekly-stats lines.
#
# Strategy: extract each command straight out of the shipped config with jq,
# rewrite the absolute paths it touches into a temp sandbox, run it with
# bash, and assert stdout and exit status. fastfetch hides a command module
# when the command exits non-zero with no output, so "hidden" means
# non-zero status and empty stdout.
#
# Run: bats tests/test_fastfetch_jsonc.bats

JSONC="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/share/ublue-os/fastfetch.jsonc"
WORKDIR=""

setup() {
    WORKDIR="$(mktemp -d)"
    mkdir -p "${WORKDIR}/var/lib/ublue-os" "${WORKDIR}/varlog" "${WORKDIR}/share/ublue-os"
}

teardown() {
    rm -rf "${WORKDIR}"
}

# Extract a module's command text by a substring of it, then sandbox the
# paths the command touches.
module_cmd() {
    local needle="$1"
    jq -r --arg n "${needle}" \
        '[.modules[] | select(type == "object") | select(.text? // "" | contains($n))][0].text' \
        "${JSONC}" \
        | sed -e "s#/var/lib/ublue-os#${WORKDIR}/var/lib/ublue-os#g" \
              -e "s#/var/log#${WORKDIR}/varlog#g" \
              -e "s#/usr/share/ublue-os#${WORKDIR}/share/ublue-os#g"
}

run_cmd() {
    local needle="$1"
    # exec 2>/dev/null mirrors fastfetch, which shows the module's stdout
    # only; bats' run would otherwise fold stderr noise into $output.
    run /bin/bash -c "exec 2>/dev/null; $(module_cmd "${needle}")"
}

# --- Forged on -------------------------------------------------------------

@test "fastfetch jsonc: Forged-on reads the install-date record" {
    printf '2026-05-27\n' >"${WORKDIR}/var/lib/ublue-os/install-date"
    run_cmd "Forged on"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Forged on May 27 2026" ]
}

@test "fastfetch jsonc: Forged-on uses the calendar year, not the ISO week-year" {
    # 2025-12-29 falls in ISO week 1 of 2026, so %G would print 2026.
    printf '2025-12-29\n' >"${WORKDIR}/var/lib/ublue-os/install-date"
    run_cmd "Forged on"
    [ "${status}" -eq 0 ]
    [ "${output}" = "Forged on Dec 29 2025" ]
}

@test "fastfetch jsonc: Forged-on falls back to /var/log without a record" {
    # The fallback keeps the original /var/log heuristic (oldest ctime entry).
    # Assert the record path is not consulted and a date still prints.
    touch "${WORKDIR}/varlog/journal"
    run_cmd "Forged on"
    [ "${status}" -eq 0 ]
    [[ "${output}" == Forged* ]]
}

@test "fastfetch jsonc: Forged-on ignores an empty install-date record" {
    : >"${WORKDIR}/var/lib/ublue-os/install-date"
    touch "${WORKDIR}/varlog/journal"
    run_cmd "Forged on"
    [ "${status}" -eq 0 ]
    # Without the [ -n "$d" ] guard an empty record would reach date -d"" and
    # fail the line entirely instead of falling back to /var/log.
    [[ "${output}" == Forged* ]]
}

@test "fastfetch jsonc: Forged-on hides itself with no record and no /var/log" {
    rmdir "${WORKDIR}/varlog"
    run_cmd "Forged on"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

# --- Weekly stats ----------------------------------------------------------

@test "fastfetch jsonc: user-count line hides the placeholder" {
    printf '…\n' >"${WORKDIR}/share/ublue-os/fastfetch-user-count"
    run_cmd "fastfetch-user-count"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "fastfetch jsonc: user-count line prints a real count" {
    printf '42\n' >"${WORKDIR}/share/ublue-os/fastfetch-user-count"
    run_cmd "fastfetch-user-count"
    [ "${status}" -eq 0 ]
    [ "${output}" = "42" ]
}

@test "fastfetch jsonc: user-count line hides a missing count file" {
    run_cmd "fastfetch-user-count"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "fastfetch jsonc: bazaar-install line hides the placeholder" {
    printf '…\n' >"${WORKDIR}/share/ublue-os/bazaar-install-count"
    run_cmd "bazaar-install-count"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}

@test "fastfetch jsonc: bazaar-install line prints a real count" {
    printf '7\n' >"${WORKDIR}/share/ublue-os/bazaar-install-count"
    run_cmd "bazaar-install-count"
    [ "${status}" -eq 0 ]
    [ "${output}" = "7" ]
}

@test "fastfetch jsonc: bazaar-install line hides a missing count file" {
    run_cmd "bazaar-install-count"
    [ "${status}" -ne 0 ]
    [ -z "${output}" ]
}
