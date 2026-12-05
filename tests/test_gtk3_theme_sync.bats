#!/usr/bin/env bats
# Tests for /usr/libexec/ublue-gtk3-theme-sync and ublue-gtk3-theme-sync.service.

setup() {
    SCRIPT="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/libexec/ublue-gtk3-theme-sync"
    UNIT_FILE="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/lib/systemd/user/ublue-gtk3-theme-sync.service"
    PRESET_FILE="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/lib/systemd/user-preset/02-ublue-gtk3-theme-sync.preset"
    OVERRIDE_FILE="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/share/glib-2.0/schemas/zz0-bluefin-gtk3-theme.gschema.override"
    MODIFICATIONS_FILE="${BATS_TEST_DIRNAME}/../system_files/bluefin/usr/share/glib-2.0/schemas/zz0-bluefin-modifications.gschema.override"
    WORKDIR="$(mktemp -d)"
    MOCK_BIN="${WORKDIR}/bin"
    STORE="${WORKDIR}/store"
    mkdir -p "${MOCK_BIN}" "${STORE}"
    export GSETTINGS_STORE="${STORE}"

    # gsettings stand-in: one file per key holding the printed GVariant. The
    # monitor reports nothing and exits, ending the watch loop after the
    # login-time sync.
    cat <<'EOF2' > "${MOCK_BIN}/gsettings"
#!/usr/bin/bash
case "$1" in
get) cat "${GSETTINGS_STORE}/$3" ;;
set) printf "'%s'\n" "$4" > "${GSETTINGS_STORE}/$3" ;;
monitor) exit 0 ;;
*) exit 2 ;;
esac
EOF2
    chmod +x "${MOCK_BIN}/gsettings"
}

teardown() {
    rm -rf "${WORKDIR}"
}

run_sync() {
    printf "'%s'\n" "$1" > "${STORE}/color-scheme"
    printf "'%s'\n" "$2" > "${STORE}/gtk-theme"
    PATH="${MOCK_BIN}:${PATH}" run bash "${SCRIPT}"
}

@test "dark style selects the dark variant" {
    run_sync prefer-dark adw-gtk3
    # The monitor ending is a failure systemd restarts.
    [ "$status" -eq 1 ]
    [ "$(cat "${STORE}/gtk-theme")" = "'adw-gtk3-dark'" ]
}

@test "default style selects the light variant" {
    run_sync default adw-gtk3-dark
    [ "$status" -eq 1 ]
    [ "$(cat "${STORE}/gtk-theme")" = "'adw-gtk3'" ]
}

@test "prefer-light selects the light variant" {
    run_sync prefer-light adw-gtk3-dark
    [ "$status" -eq 1 ]
    [ "$(cat "${STORE}/gtk-theme")" = "'adw-gtk3'" ]
}

@test "a theme picked by hand is left alone" {
    run_sync prefer-dark Adwaita
    [ "$status" -eq 1 ]
    [ "$(cat "${STORE}/gtk-theme")" = "'Adwaita'" ]
}

@test "unit is skipped when adw-gtk3-dark is not installed" {
    grep -qx 'ConditionPathExists=/usr/share/themes/adw-gtk3-dark' "${UNIT_FILE}"
}

@test "unit skips greeter sessions and runs the script" {
    grep -qx 'ConditionEnvironment=!XDG_SESSION_CLASS=greeter' "${UNIT_FILE}"
    grep -qx 'ExecStart=/usr/libexec/ublue-gtk3-theme-sync' "${UNIT_FILE}"
}

@test "preset enables the unit" {
    grep -qx 'enable ublue-gtk3-theme-sync.service' "${PRESET_FILE}"
}

@test "gtk3-theme override defaults gtk-theme to adw-gtk3" {
    grep -qx "gtk-theme='adw-gtk3'" "${OVERRIDE_FILE}"
}

@test "gtk-theme default stays out of zz0-bluefin-modifications" {
    # Dakota copies zz0-bluefin-modifications and does not ship adw-gtk3;
    # the key lives in its own file so Dakota can remove it.
    ! grep -q '^gtk-theme=' "${MODIFICATIONS_FILE}"
}
