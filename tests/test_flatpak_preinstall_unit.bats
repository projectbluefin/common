#!/usr/bin/env bats
# flatpak-preinstall.service runs in the background: boot targets must not
# wait for the first-boot Flatpak download.

UNIT="${BATS_TEST_DIRNAME}/../system_files/shared/usr/lib/systemd/system/flatpak-preinstall.service"

# key SECTION KEY: print every value of KEY inside [SECTION].
key() {
    awk -v s="[$1]" -v k="$2" '
        /^\[/ { in_s = ($0 == s); next }
        in_s && index($0, k "=") == 1 { print substr($0, length(k) + 2) }
    ' "$UNIT"
}

@test "unit drops default dependencies so targets do not wait for it" {
    [ "$(key Unit DefaultDependencies)" = "no" ]
}

@test "unit keeps the ordering default dependencies gave it" {
    [ "$(key Unit Requires)" = "sysinit.target" ]
    after="$(key Unit After)"
    for t in sysinit.target basic.target network-online.target; do
        [[ " ${after} " == *" ${t} "* ]]
    done
    [ "$(key Unit Wants)" = "network-online.target" ]
    [ "$(key Unit Conflicts)" = "shutdown.target" ]
    [ "$(key Unit Before)" = "shutdown.target" ]
}

@test "unit is not ordered before any boot target" {
    ! key Unit Before | grep -qE '(multi-user|graphical)\.target'
}

@test "start limits live in the Unit section" {
    [ "$(key Unit StartLimitIntervalSec)" = "600" ]
    [ "$(key Unit StartLimitBurst)" = "3" ]
    [ -z "$(key Service StartLimitBurst)" ]
}

@test "service runs at low CPU and idle IO priority" {
    [ "$(key Service Nice)" = "10" ]
    [ "$(key Service IOSchedulingClass)" = "idle" ]
}

@test "service still skips images without flatpak preinstall" {
    [ "$(key Service ExecCondition)" = "/bin/sh -c 'flatpak preinstall --help >/dev/null 2>&1'" ]
    [ "$(key Service ExecStart)" = "/usr/bin/flatpak preinstall -y" ]
    [ "$(key Service Type)" = "oneshot" ]
}

@test "unit is still pulled in by multi-user.target" {
    [ "$(key Install WantedBy)" = "multi-user.target" ]
}
