#!/usr/bin/env bats
# Tests for system_files/shared/usr/lib/udev/rules.d
#
# Covers issue #1503: 92-viia.rules (now 70-viia.rules) matched every hidraw node and set
# MODE="0666", so any local uid could read raw keystrokes or drive FIDO keys.
# Issue #1981: a vendor filter does not make a world-accessible mode safe
# (50-zsa.rules exposed keystrokes that way), so no rule may set one. Rules
# grant access with the seat-local uaccess tag instead.
#
# Run: bats tests/test_udev_rules.bats

RULES_DIR="$BATS_TEST_DIRNAME/../system_files/shared/usr/lib/udev/rules.d"
VIIA_RULES="${RULES_DIR}/70-viia.rules"
# Issue #1681: rootless printer apps need write access to USB printer nodes.
PRINTER_RULES="${RULES_DIR}/70-usb-printer-uaccess.rules"

# Print the rule lines (comments and blanks stripped) of a rules file.
_rule_lines() {
    grep -vE '^[[:space:]]*(#|$)' "$1"
}

@test "70-viia.rules exists in the shared system files" {
    [ -f "${VIIA_RULES}" ]
}

@test "70-viia.rules keeps the seat-local uaccess tag for usevia.app" {
    run _rule_lines "${VIIA_RULES}"
    [ "$status" -eq 0 ]
    [[ "$output" == *'KERNEL=="hidraw*"'* ]]
    [[ "$output" == *'TAG+="uaccess"'* ]]
}

@test "70-viia.rules does not set a MODE on every hidraw node" {
    run _rule_lines "${VIIA_RULES}"
    [ "$status" -eq 0 ]
    [[ "$output" != *'MODE'* ]]
}

@test "70-usb-printer-uaccess.rules exists in the shared system files" {
    [ -f "${PRINTER_RULES}" ]
}

@test "70-usb-printer-uaccess.rules tags USB printer-class devices with uaccess" {
    run _rule_lines "${PRINTER_RULES}"
    [ "$status" -eq 0 ]
    [[ "$output" == *'SUBSYSTEM=="usb"'* ]]
    [[ "$output" == *'ENV{DEVTYPE}=="usb_device"'* ]]
    [[ "$output" == *'ENV{ID_USB_INTERFACES}=="*:0701??:*"'* ]]
    [[ "$output" == *'TAG+="uaccess"'* ]]
}

@test "70-usb-printer-uaccess.rules leaves MODE and GROUP to systemd" {
    run _rule_lines "${PRINTER_RULES}"
    [ "$status" -eq 0 ]
    [[ "$output" != *'MODE'* ]]
    [[ "$output" != *'GROUP'* ]]
}

@test "uaccess rules sort before systemd's 73-seat-late.rules" {
    local late=""
    local f
    for f in "${RULES_DIR}"/*.rules; do
        _rule_lines "$f" | grep -q 'TAG+="uaccess"' || continue
        [[ "$(basename "$f")" < "73-seat-late.rules" ]] || late+="$(basename "$f") "
    done
    if [ -n "$late" ]; then
        echo "uaccess tag set after 73-seat-late.rules (never applied): $late"
        return 1
    fi
}

@test "no rule grants a world-accessible mode" {
    local offenders=""
    local f line
    for f in "${RULES_DIR}"/*.rules; do
        while IFS= read -r line; do
            [[ "$line" =~ MODE[[:space:]]*:?=[[:space:]]*\"[0-7]*[1-7]\" ]] || continue
            offenders+="$(basename "$f"): ${line}"$'\n'
        done < <(_rule_lines "$f")
    done
    if [ -n "$offenders" ]; then
        echo "world-accessible rules (use TAG+=\"uaccess\" instead):"
        echo "$offenders"
        return 1
    fi
}

# SUBSYSTEMS, KERNELS and ATTRS also match a node's parents, so on their own they
# would hand out every node below a USB device, including /dev/input/event*.
@test "uaccess rules match the node's own subsystem or kernel name" {
    local offenders=""
    local f line
    for f in "${RULES_DIR}"/*.rules; do
        while IFS= read -r line; do
            [[ "$line" == *'TAG+="uaccess"'* ]] || continue
            [[ "$line" == *'SUBSYSTEM=="'* || "$line" == *'KERNEL=="'* ]] && continue
            offenders+="$(basename "$f"): ${line}"$'\n'
        done < <(_rule_lines "$f")
    done
    if [ -n "$offenders" ]; then
        echo "uaccess rules that only match on a parent device:"
        echo "$offenders"
        return 1
    fi
}
