#!/usr/bin/env bats
# Common owns every uupd file except the binary (issue #1822): the services,
# timer, config.json and polkit rule. Editions ship only /usr/bin/uupd.
#
# Run: bats tests/test_uupd_units.bats

SHARED="${BATS_TEST_DIRNAME}/../system_files/shared"
UNITS="${SHARED}/usr/lib/systemd/system"
CONFIG="${SHARED}/etc/uupd/config.json"
RULES="${SHARED}/usr/share/polkit-1/rules.d/uupd.rules"

# key FILE SECTION KEY: print every value of KEY inside [SECTION] of FILE.
key() {
    awk -v s="[$2]" -v k="$3" '
        /^\[/ { in_s = ($0 == s); next }
        in_s && index($0, k "=") == 1 { print substr($0, length(k) + 2) }
    ' "$1"
}

@test "Common ships every uupd unit, the config and the polkit rule" {
    for f in uupd.service uupd-manual.service uupd.timer uupd-resume.timer uupd-on-ac.service; do
        [ -f "${UNITS}/${f}" ]
    done
    [ -f "${UNITS}/uupd.service.d/10-bluefin.conf" ]
    [ -f "${CONFIG}" ]
    [ -f "${RULES}" ]
}

@test "uupd.timer keeps the four-a-day schedule for every edition" {
    [ "$(key "${UNITS}/uupd.timer" Timer OnCalendar)" = "*-*-* 00,06,12,18:00:00" ]
    [ "$(key "${UNITS}/uupd.timer" Timer RandomizedDelaySec)" = "10m" ]
    [ "$(key "${UNITS}/uupd.timer" Timer Persistent)" = "true" ]
}

@test "uupd.service skips distrobox and waits for the network" {
    exec_start="$(key "${UNITS}/uupd.service" Service ExecStart)"
    [[ "${exec_start}" == /usr/bin/uupd\ * ]]
    [[ " ${exec_start} " == *" --disable-module-distrobox "* ]]
    [ "$(key "${UNITS}/uupd.service" Unit Wants)" = "network-online.target" ]
    [ "$(key "${UNITS}/uupd.service" Unit After)" = "network-online.target" ]
    [ "$(key "${UNITS}/uupd.service" Service Type)" = "oneshot" ]
}

@test "uupd-manual.service skips hardware checks and takes distrobox from config.json" {
    exec_start="$(key "${UNITS}/uupd-manual.service" Service ExecStart)"
    [[ "${exec_start}" == /usr/bin/uupd\ * ]]
    [[ " ${exec_start} " == *" --hw-check=false "* ]]
    [[ " ${exec_start} " != *"--disable-module-distrobox"* ]]
    [ "$(key "${UNITS}/uupd-manual.service" Unit After)" = "network-online.target" ]
}

@test "config.json disables distrobox and states uupd's hardware check values" {
    run python3 -c '
import json, sys
c = json.load(open(sys.argv[1]))
assert c["modules"]["distrobox"]["disable"] is True
assert c["checks"]["hardware"] == {
    "enable": True,
    "bat-min-percent": 20,
    "cpu-max-percent": 50,
    "mem-max-percent": 90,
    "net-max-bytes": 700000,
}, c["checks"]["hardware"]
' "${CONFIG}"
    [ "$status" -eq 0 ]
}

@test "polkit rule covers only the two uupd services" {
    grep -qF '"org.freedesktop.systemd1.manage-units"' "${RULES}"
    run grep -oE 'case "[^"]+"' "${RULES}"
    [ "$status" -eq 0 ]
    [ "$output" = $'case "uupd.service"\ncase "uupd-manual.service"' ]
}

@test "polkit rule is not shipped under /etc" {
    [ ! -e "${SHARED}/etc/polkit-1/rules.d/uupd.rules" ]
}
