#!/usr/bin/env bats
# Tests for the Fonts app collection.
#
# Asserts that the package whose download is refused stays out and that its
# two free replacements stay in. Only cask lines are matched. Pure content
# assertions, no real Homebrew.
#
# Run: bats tests/test_fonts_brewfile.bats

BREWFILE="${BATS_TEST_DIRNAME}/../system_files/shared/usr/share/ublue-os/homebrew/fonts.Brewfile"

@test "fonts bundle does not install the Internet Archive Microsoft Office fonts" {
    run grep -nE '^[[:space:]]*cask "([^"]*/)?font-microsoft-office"' "${BREWFILE}"
    [ "${status}" -eq 1 ]
}

@test "fonts bundle installs Carlito in place of Calibri" {
    grep -qFx 'cask "font-carlito"' "${BREWFILE}"
}

@test "fonts bundle installs Caladea in place of Cambria" {
    grep -qFx 'cask "font-caladea"' "${BREWFILE}"
}
