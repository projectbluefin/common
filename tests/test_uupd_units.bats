#!/usr/bin/env bats
# Common owns every uupd file except the binary (issue #1822): the services,
# timer, config.json and polkit rule. Editions ship only /usr/bin/uupd.
# The polkit rule only skips authentication for local active users and wheel
# (issue #1868).
#
# Run: bats tests/test_uupd_units.bats

SHARED="${BATS_TEST_DIRNAME}/../system_files/shared"
UNITS="${SHARED}/usr/lib/systemd/system"
CONFIG="${SHARED}/etc/uupd/config.json"
LOCKED_BREW="${SHARED}/usr/libexec/bluefin-brew-locked"
RULES="${SHARED}/usr/share/polkit-1/rules.d/uupd.rules"

# key FILE SECTION KEY: print every value of KEY inside [SECTION] of FILE.
key() {
    awk -v s="[$2]" -v k="$3" '
        /^\[/ { in_s = ($0 == s); next }
        in_s && index($0, k "=") == 1 { print substr($0, length(k) + 2) }
    ' "$1"
}

# rule_result UNIT LOCAL ACTIVE WHEEL [ACTION]: evaluate the shipped polkit
# rule with a stub subject and print the result it returns. polkit rules are
# JavaScript, so node runs the file without a D-Bus session.
rule_result() {
    node - "${RULES}" "$@" <<'JS'
const fs = require("fs");
const rules = [];
global.polkit = {
    Result: { YES: "YES", NOT_HANDLED: "NOT_HANDLED" },
    addRule(fn) { rules.push(fn); },
};
eval(fs.readFileSync(process.argv[2], "utf8"));
const [unit, local, active, wheel, actionId] = process.argv.slice(3);
const subject = {
    local: local === "1",
    active: active === "1",
    isInGroup: (group) => group === "wheel" && wheel === "1",
};
const action = {
    id: actionId || "org.freedesktop.systemd1.manage-units",
    lookup: (key) => (key === "unit" ? unit : undefined),
};
const result = rules[0](action, subject);
process.stdout.write(result === undefined ? "NOT_HANDLED" : String(result));
JS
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

@test "config.json disables distrobox, wraps brew, and states uupd's hardware check values" {
    [ -x "${LOCKED_BREW}" ]
    run python3 -c '
import json, sys
c = json.load(open(sys.argv[1]))
assert c["modules"]["brew"]["path"] == "/usr/libexec/bluefin-brew-locked", c["modules"]["brew"]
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

@test "bluefin-brew-locked serializes concurrent brew invocations" {
    prefix="${BATS_TEST_TMPDIR}/linuxbrew"
    mkdir -p "${prefix}/bin"
    cat > "${prefix}/bin/brew" <<'BREW'
#!/bin/sh
set -eu
marker="${BLUEFIN_BREW_PREFIX}/in-flight"
if ! (set -C; : > "${marker}") 2>/dev/null; then
    echo "overlap detected" >&2
    exit 99
fi
sleep 0.3
rm -f "${marker}"
printf '%s\n' "$*" >> "${BLUEFIN_BREW_PREFIX}/calls.log"
BREW
    chmod +x "${prefix}/bin/brew"

    BLUEFIN_BREW_PREFIX="${prefix}" "${LOCKED_BREW}" update &
    pid1=$!
    BLUEFIN_BREW_PREFIX="${prefix}" "${LOCKED_BREW}" upgrade -y &
    pid2=$!

    wait "${pid1}"
    wait "${pid2}"

    [ "$(wc -l < "${prefix}/calls.log")" -eq 2 ]
}

@test "polkit rule covers only the two uupd services" {
    grep -qF '"org.freedesktop.systemd1.manage-units"' "${RULES}"
    run grep -oE 'case "[^"]+"' "${RULES}"
    [ "$status" -eq 0 ]
    [ "$output" = $'case "uupd.service"\ncase "uupd-manual.service"' ]
}

@test "polkit rule lets a local active user start either update service" {
    command -v node >/dev/null || skip "node is not installed"
    [ "$(rule_result uupd.service 1 1 0)" = YES ]
    [ "$(rule_result uupd-manual.service 1 1 0)" = YES ]
}

@test "polkit rule lets wheel start the update services from any session" {
    command -v node >/dev/null || skip "node is not installed"
    [ "$(rule_result uupd.service 0 0 1)" = YES ]
    [ "$(rule_result uupd-manual.service 0 0 1)" = YES ]
}

@test "polkit rule makes remote or inactive non-wheel users authenticate" {
    command -v node >/dev/null || skip "node is not installed"
    [ "$(rule_result uupd.service 0 0 0)" = NOT_HANDLED ]
    [ "$(rule_result uupd.service 1 0 0)" = NOT_HANDLED ]
    [ "$(rule_result uupd.service 0 1 0)" = NOT_HANDLED ]
    [ "$(rule_result uupd-manual.service 0 0 0)" = NOT_HANDLED ]
}

@test "polkit rule leaves other units and actions to the default policy" {
    command -v node >/dev/null || skip "node is not installed"
    [ "$(rule_result uupd.timer 1 1 0)" = NOT_HANDLED ]
    [ "$(rule_result uupd.timer 0 0 1)" = NOT_HANDLED ]
    [ "$(rule_result uupd.service 1 1 0 org.freedesktop.systemd1.reload-daemon)" = NOT_HANDLED ]
}

# An edition that ships its own /etc/polkit-1/rules.d/uupd.rules (Dakota's
# dakota-config-uupd does today) shadows this rule, because polkit loads the
# /etc copy when both directories hold the same basename. This test covers
# Common's tree only; whether an image ships such a copy is that edition's
# contract test to assert.
@test "polkit rule is not shipped under /etc" {
    [ ! -e "${SHARED}/etc/polkit-1/rules.d/uupd.rules" ]
}
