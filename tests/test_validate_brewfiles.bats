#!/usr/bin/env bats
# All commands use a fake brew, never the host's package manager.
bats_require_minimum_version 1.5.0

setup() {
    WORKDIR=$(mktemp -d)
    ROOT="${BATS_TEST_DIRNAME}/.."
    SCRIPT="${ROOT}/scripts/validate-brewfiles.sh"
    export FIXTURES="${WORKDIR}/Brewfiles with spaces"
    export CALLS="${WORKDIR}/calls" TAPS="${WORKDIR}/taps"
    export TMPDIR="${WORKDIR}/scratch"
    mkdir -p "${FIXTURES}" "${TMPDIR}" "${WORKDIR}/bin"
    touch "${CALLS}"
    cat > "${WORKDIR}/bin/brew" <<'MOCK'
#!/bin/bash
printf '%s|%s|%s\n' "${1:-}" "${2:-}" "${@: -1}" >> "${CALLS}"
case "$1" in
    bundle)
        cp "${2#--file=}" "${TAPS}"
        if [[ "${MOCK_TAP_STATUS:-0}" != 0 ]]; then
            echo 'tap stdout diagnostic'
            echo 'tap stderr: authentication/network/trust error' >&2
            exit "${MOCK_TAP_STATUS}"
        fi
        ;;
    info)
        [[ $# -eq 4 && "$3" == -- ]] || exit 99
        case " ${MOCK_INFO_FAILURES:-} " in
            *" $4 "*)
                echo 'metadata stdout diagnostic'
                echo "${MOCK_INFO_ERROR:-metadata stderr: cask unavailable}" >&2
                exit 42
                ;;
        esac
        ;;
    trust)
        [[ $# -eq 4 && "$3" == -- ]] || exit 99
        [[ "${MOCK_TRUST_STATUS:-0}" == 0 ]] || { echo 'trust failed' >&2; exit "${MOCK_TRUST_STATUS}"; }
        ;;
    *) echo "unexpected brew operation: $*" >&2; exit 99 ;;
esac
MOCK
    chmod +x "${WORKDIR}/bin/brew"
    # Fake curl for Flathub and FlatPark lookups: the URL is the last argument.
    cat > "${WORKDIR}/bin/curl" <<'MOCK'
#!/bin/bash
printf '%s\n' "${@: -1}" >> "${WORKDIR}/curl_calls"
case " ${MOCK_FLATPAK_FAILURES:-} " in
    *" ${@: -1} "*)
        code="${MOCK_FLATPAK_EXIT:-22}"
        if [[ "${code}" -eq 22 ]]; then
            echo 'curl: (22) The requested URL returned error: 404' >&2
        else
            echo "curl: (${code}) mocked transport error" >&2
        fi
        exit "${code}"
        ;;
esac
# The FlatPark index is written to the -o path.
if [[ "${@: -1}" == */search-index.json ]]; then
    while [[ "$1" != -o ]]; do shift; done
    printf '%s' "${MOCK_FLATPARK_INDEX:-[]}" > "$2"
fi
MOCK
    chmod +x "${WORKDIR}/bin/curl"
    export WORKDIR
    export PATH="${WORKDIR}/bin:${PATH}"
}

teardown() {
    rm -rf "${WORKDIR}"
}

# The default roots include shipped Brewfiles: list their FlatPark apps in the fake index.
mock_shipped_flatpark_index() {
    MOCK_FLATPARK_INDEX="$(grep -rhE '^flatpak .*flatpark' "${ROOT}/system_files" | cut -d'"' -f2 | jq -Rnc '[inputs | {id: .}]')"
    export MOCK_FLATPARK_INDEX
}

@test "validator checks formulas and casks recursively with source lines" {
    mkdir "${FIXTURES}/nested"
    printf '  brew "ripgrep" # comment\n' > "${FIXTURES}/nested/test.Brewfile"
    echo "  cask 'demo', args: { no_quarantine: true }" >> "${FIXTURES}/nested/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"test.Brewfile:1: formula ripgrep"* ]]
    [[ "${output}" == *"test.Brewfile:2: cask demo"* ]]
    [[ "${output}" == *"1 Brewfiles, 2 package checks, 0 failures"* ]]
    grep -qFx 'info|--formula|ripgrep' "${CALLS}"
    grep -qFx 'info|--cask|demo' "${CALLS}"
    [ ! -e "${TAPS}" ]
}

@test "validator syncs all declared taps before any package checks" {
    printf 'tap "one/tap", trusted: true\ncask "one/tap/demo"\n' > "${FIXTURES}/a.Brewfile"
    printf 'tap "two/tap", trusted: true\ntap "one/tap", trusted: true\n' > "${FIXTURES}/z.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    grep -qFx 'tap "one/tap", trusted: true' "${TAPS}"
    grep -qFx 'tap "two/tap", trusted: true' "${TAPS}"
    [ "$(wc -l < "${TAPS}")" -eq 2 ]
    [[ "$(head -1 "${CALLS}")" == bundle\|* ]]
    run ! grep -qE '^[[:space:]]*(brew|cask) ' "${TAPS}"
}

# Ruby interpolation fixtures must stay literal in the shell.
# shellcheck disable=SC2016
@test "computed tap lines fail closed without reaching brew bundle" {
    # One run per fixture: the validator exits at the first non-literal tap.
    local fixture
    local -a cases=(
        'tap "evil/#{"x"}/tap"'
        'tap "x/y" if system("id")'
        'tap "x/y"; system("id")'
        'tap "x/#$0/tap"'
        'tap "x/#@y/tap"'
        # An escaped quote ends the string later for Ruby than for the regex,
        # so the "comment" after it is live code.
        'tap "a\"# " ; system("id") #'
        "tap 'x\\' # ' ; system(\"id\") #"
    )
    for fixture in "${cases[@]}"; do
        rm -rf "${FIXTURES}" && mkdir -p "${FIXTURES}"
        : > "${CALLS}"
        printf '%s\nbrew "ripgrep"\n' "${fixture}" > "${FIXTURES}/test.Brewfile"
        run bash "${SCRIPT}" "${FIXTURES}"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"test.Brewfile:1: expected a quoted literal tap declaration: ${fixture}"* ]]
        [[ "${output}" == *"refusing to evaluate non-literal tap lines"* ]]
        run ! grep -q '^bundle|' "${CALLS}"
        run ! grep -q '^info|' "${CALLS}"
    done
}

@test "tap failure is fatal and preserves both output streams" {
    printf 'tap "broken/tap", trusted: true\ncask "demo"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_TAP_STATUS=17 run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"tap setup (exit 17)"* ]]
    [[ "${output}" == *"Package checks were not run"* ]]
    [[ "${output}" == *"Command: brew bundle"* ]]
    [[ "${output}" == *"broken/tap"* ]]
    [[ "${output}" == *"tap stdout diagnostic"* ]]
    [[ "${output}" == *"tap stderr: authentication/network/trust error"* ]]
    run ! grep -q '^info|' "${CALLS}"
}

@test "cask failure reports file line command exit code and original error" {
    printf '# heading\ncask "missing"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_INFO_FAILURES=missing run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"${FIXTURES}/test.Brewfile:2: cask missing (exit 42)"* ]]
    [[ "${output}" == *"Command: brew info --cask -- missing"* ]]
    [[ "${output}" == *"metadata stdout diagnostic"* ]]
    [[ "${output}" == *"metadata stderr: cask unavailable"* ]]
    [[ "${output}" == *"1 package checks, 1 failures"* ]]
}

@test "ambiguity is not mislabeled as a missing tap" {
    echo 'cask "wallpapers"' > "${FIXTURES}/test.Brewfile"
    MOCK_INFO_FAILURES=wallpapers MOCK_INFO_ERROR='Cask wallpapers exists in multiple taps: frostyard/tap, ublue-os/tap' \
        run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"exists in multiple taps: frostyard/tap, ublue-os/tap"* ]]
    [[ "${output}" != *"invalid or missing tap"* ]]
}

@test "validator reports every failure and continues through later files" {
    printf 'cask "missing"\nbrew "ripgrep"\n' > "${FIXTURES}/a.Brewfile"
    printf 'brew "other"\ncask "good"\n' > "${FIXTURES}/z.Brewfile"
    MOCK_INFO_FAILURES='missing other' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"2 Brewfiles, 4 package checks, 2 failures"* ]]
    grep -qFx 'info|--formula|ripgrep' "${CALLS}"
    grep -qFx 'info|--cask|good' "${CALLS}"
}

@test "validator checks final declaration without newline and ignores comments" {
    printf '# cask "ignored"\nbrew "ripgrep"' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [ "$(wc -l < "${CALLS}")" -eq 1 ]
    grep -qFx 'info|--formula|ripgrep' "${CALLS}"
}

@test "malformed and computed declarations fail instead of disappearing" {
    printf 'brew "missing-close\ncask package_name\nbrew "good"\ncask(package_name)\n' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:1: expected a quoted literal"* ]]
    [[ "${output}" == *"test.Brewfile:2: expected a quoted literal"* ]]
    [[ "${output}" == *"test.Brewfile:4: expected a quoted literal"* ]]
    [[ "${output}" == *"1 package checks, 3 failures"* ]]
}

# The malicious command substitution must stay literal in both fixture and assertion.
# shellcheck disable=SC2016
@test "package names are passed as data and never evaluated as shell code" {
    printf 'cask "$(touch %s/pwned)"\n' "${WORKDIR}" > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [ ! -e "${WORKDIR}/pwned" ]
    grep -qF 'info|--cask|$(touch ' "${CALLS}"
}

@test "validator fails for nonexistent or empty directories and invalid arguments" {
    run bash "${SCRIPT}" "${WORKDIR}/missing"
    [ "${status}" -eq 2 ]
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"No Brewfiles found"* ]]
    run bash "${SCRIPT}" "${FIXTURES}" "${WORKDIR}/missing"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"does not exist"* ]]
    [ ! -s "${CALLS}" ]
}

@test "validator reports missing Homebrew before running any commands" {
    rm "${WORKDIR}/bin/brew"
    run /usr/bin/env PATH="${WORKDIR}/bin" /bin/bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 2 ]
    [[ "${output}" == *"Homebrew is required"* ]]
}

@test "validator cleans scratch files on success and failure" {
    echo 'cask "missing"' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [ -z "$(ls -A "${TMPDIR}")" ]
    MOCK_INFO_FAILURES=missing run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [ -z "$(ls -A "${TMPDIR}")" ]
}

@test "repository artwork and Zed use the intended unambiguous cask names" {
    local shared="${ROOT}/system_files/shared/usr/share/ublue-os/homebrew"
    local name
    for name in bazzite-wallpapers framework-wallpapers; do
        grep -qFx "cask \"ublue-os/tap/${name}\"" "${shared}/artwork.Brewfile"
    done
    grep -qFx 'cask "projectbluefin/tap/bluefin-wallpapers-extra"' "${shared}/artwork.Brewfile"
    grep -qFx 'tap "projectbluefin/tap", trusted: true' "${shared}/artwork.Brewfile"
    grep -qFx 'cask "zed"' "${shared}/experimental-ide.Brewfile"
    grep -qFx 'tap "ublue-os/tap", trusted: true' "${shared}/experimental-ide.Brewfile"
    run ! grep -q 'ublue-os/experimental-tap/zed-linux' "${shared}/experimental-ide.Brewfile"
}

@test "validator trusts only the items a Brewfile declares trusted, before checking them" {
    printf 'tap "other/tap", trusted: true\nbrew "third/tap/tool", trusted: true\nbrew "other/tap/plain"\ncask "third/tap/app", trusted: true # note\n' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    grep -qFx 'trust|--formula|third/tap/tool' "${CALLS}"
    grep -qFx 'trust|--cask|third/tap/app' "${CALLS}"
    run ! grep -qF 'trust|--formula|other/tap/plain' "${CALLS}"
    [ "$(grep -n 'third/tap/tool' "${CALLS}" | head -1 | cut -d: -f2)" = 'trust|--formula|third/tap/tool' ]
}

@test "a failed trust is reported and the item is not checked" {
    printf 'brew "third/tap/tool", trusted: true\n' > "${FIXTURES}/test.Brewfile"
    MOCK_TRUST_STATUS=3 run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not trust formula third/tap/tool"* ]]
    run ! grep -qF 'info|--formula|third/tap/tool' "${CALLS}"
}

@test "a trusted third-party entry passes" {
    printf 'tap "third/tap"\nbrew "third/tap/tool", trusted: true\n' > "${FIXTURES}/item.Brewfile"
    printf 'tap "Other/Tap", trusted: true\ncask "other/tap/App"\ntap "x/homebrew-y", trusted: true\nbrew "x/y/z"\nbrew "third/tap/more",trusted:true,\n' > "${FIXTURES}/tap.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"4 package checks, 0 failures"* ]]
    grep -qFx 'trust|--formula|third/tap/more' "${CALLS}"
    grep -qFx 'info|--formula|third/tap/tool' "${CALLS}"
    grep -qFx 'info|--cask|other/tap/App' "${CALLS}"
}

@test "an untrusted third-party entry fails with a clear message and is not checked" {
    printf 'tap "third/tap"\nbrew "third/tap/tool"\ncask "third/tap/app", trusted: false\n' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"FAIL: ${FIXTURES}/test.Brewfile:2: third-party formula third/tap/tool needs trusted: true"* ]]
    [[ "${output}" == *"FAIL: ${FIXTURES}/test.Brewfile:3: third-party cask third/tap/app needs trusted: true"* ]]
    [[ "${output}" == *"2 package checks, 2 failures"* ]]
    run ! grep -q '^info|' "${CALLS}"
    run ! grep -q '^trust|' "${CALLS}"
}

@test "tap trust declared in another Brewfile does not cover this one" {
    printf 'tap "third/tap", trusted: true\n' > "${FIXTURES}/a.Brewfile"
    printf 'tap "third/tap"\nbrew "third/tap/tool" # trusted: true\n' > "${FIXTURES}/z.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"z.Brewfile:2: third-party formula third/tap/tool needs trusted: true"* ]]
}

@test "official and bare entries need no trust" {
    printf 'brew "homebrew/core/ripgrep"\ncask "homebrew/cask/demo"\nbrew "jq"\n' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"3 package checks, 0 failures"* ]]
}

# Ruby fixtures must stay literal in the shell.
# shellcheck disable=SC2016
@test "a non-literal trusted value is rejected without trusting or checking the item" {
    local fixture
    local -a cases=(
        'brew "third/tap/tool", trusted: ENV["CI"]'
        'brew "third/tap/tool", trusted: system("id")'
        'brew "third/tap/tool", trusted: "true"'
        'brew "third/tap/tool", trusted: true_value'
        'brew "jq", trusted: !false'
        # A "#" inside a Ruby string must not hide a later duplicate key.
        'brew "third/tap/tool", trusted: true, link: "#", trusted: false'
        'brew "third/tap/tool", trusted: false, trusted: true'
    )
    for fixture in "${cases[@]}"; do
        : > "${CALLS}"
        printf '%s\n' "${fixture}" > "${FIXTURES}/test.Brewfile"
        run bash "${SCRIPT}" "${FIXTURES}"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"test.Brewfile:1: trusted: must be the literal true or false: ${fixture}"* ]]
        run ! grep -q '^trust|' "${CALLS}"
        run ! grep -q '^info|' "${CALLS}"
    done
}

@test "every third-party entry in the shipped Brewfiles declares trust" {
    run bash "${SCRIPT}" "${ROOT}/system_files/shared/usr/share/ublue-os/homebrew"
    [ "${status}" -eq 0 ]
    [[ "${output}" != *"needs trusted: true"* ]]
}

@test "validator checks Brewfiles from every directory given" {
    mkdir -p "${WORKDIR}/second"
    echo 'cask "one"' > "${FIXTURES}/a.Brewfile"
    echo 'cask "two"' > "${WORKDIR}/second/b.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}" "${WORKDIR}/second"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"a.Brewfile:1: cask one"* ]]
    [[ "${output}" == *"b.Brewfile:1: cask two"* ]]
}

@test "default run covers the shipped OEM Brewfiles" {
    cd "${ROOT}"
    mock_shipped_flatpark_index
    run bash "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"oem/ASUS/packages.Brewfile"* ]]
    [[ "${output}" == *"oem/Framework/packages.Brewfile"* ]]
}

@test "valid flatpak IDs are looked up on Flathub and pass" {
    printf 'flatpak "org.example.App"\nflatpak '"'"'com.example.Other_App'"'"' # note\nflatpak "org.gnome.font-viewer"\n' > "${FIXTURES}/test.Brewfile"
    run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"test.Brewfile:1: flatpak org.example.App"* ]]
    [[ "${output}" == *"test.Brewfile:3: flatpak org.gnome.font-viewer"* ]]
    [[ "${output}" == *"3 package checks, 0 failures"* ]]
    grep -qFx 'https://flathub.org/api/v2/appstream/org.example.App' "${WORKDIR}/curl_calls"
}

@test "an unknown flatpak ID fails with file and line" {
    printf 'flatpak "org.example.Good"\nflatpak "org.example.Missing"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_FLATPAK_FAILURES='https://flathub.org/api/v2/appstream/org.example.Missing' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:2: flatpak org.example.Missing not found on Flathub"* ]]
    [[ "${output}" == *"2 package checks, 1 failures"* ]]
}

@test "malformed flatpak IDs fail without a Flathub lookup" {
    local id
    for id in 'nodots' 'two.parts' '1org.example.App' 'org.my-example.App' 'org..App' 'org.exa mple.App'; do
        rm -f "${WORKDIR}/curl_calls"
        printf 'flatpak "%s"\n' "${id}" > "${FIXTURES}/test.Brewfile"
        run bash "${SCRIPT}" "${FIXTURES}"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"test.Brewfile:1: malformed flatpak app ID: ${id}"* ]]
        [ ! -e "${WORKDIR}/curl_calls" ]
    done
}

# Ruby fixtures must stay literal in the shell.
# shellcheck disable=SC2016
@test "non-literal flatpak lines fail closed" {
    local fixture
    local -a cases=(
        'flatpak app_id'
        'flatpak "org.example.#{x}"'
        'flatpak "org.example.App" if system("id")'
        'flatpak("org.example.App")'
        'flatpak "org.example.App", remote: "evil"'
    )
    for fixture in "${cases[@]}"; do
        rm -f "${WORKDIR}/curl_calls"
        printf '%s\n' "${fixture}" > "${FIXTURES}/test.Brewfile"
        run bash "${SCRIPT}" "${FIXTURES}"
        [ "${status}" -eq 1 ]
        [[ "${output}" == *"test.Brewfile:1: expected a quoted literal flatpak app ID: ${fixture}"* ]]
        [ ! -e "${WORKDIR}/curl_calls" ]
    done
}

@test "FlatPark entries are checked against the FlatPark index, fetched once" {
    printf 'flatpak "org.example.One", remote: "flatpark"\nflatpak '"'"'org.example.Two'"'"', remote: '"'"'flatpark'"'"' # note\n' > "${FIXTURES}/test.Brewfile"
    MOCK_FLATPARK_INDEX='[{"id":"org.example.One"},{"id":"org.example.Two"}]' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"2 package checks, 0 failures"* ]]
    [ "$(cat "${WORKDIR}/curl_calls")" = "https://flatpark.org/search-index.json" ]
}

@test "an app missing from the FlatPark index fails" {
    printf 'flatpak "org.example.Missing", remote: "flatpark"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_FLATPARK_INDEX='[{"id":"org.example.Other"}]' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:1: flatpak org.example.Missing not found on FlatPark"* ]]
}

@test "an unreachable FlatPark index fails closed" {
    printf 'flatpak "org.example.App", remote: "flatpark"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_FLATPAK_FAILURES='https://flatpark.org/search-index.json' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"could not fetch the FlatPark index for org.example.App"* ]]
}

@test "an app denied by the FlatPark filter fails" {
    printf 'deny app/org.example.Denied/*\n' > "${WORKDIR}/flatpark.filter"
    printf 'flatpak "org.example.Denied", remote: "flatpark"\n' > "${FIXTURES}/test.Brewfile"
    FLATPARK_FILTER="${WORKDIR}/flatpark.filter" MOCK_FLATPARK_INDEX='[{"id":"org.example.Denied"}]' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:1: flatpak org.example.Denied is denied by FlatPark filter"* ]]
}

@test "an unreadable FlatPark filter fails closed" {
    printf 'flatpak "org.example.App", remote: "flatpark"\n' > "${FIXTURES}/test.Brewfile"
    FLATPARK_FILTER="${WORKDIR}/missing.filter" MOCK_FLATPARK_INDEX='[{"id":"org.example.App"}]' run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:1: could not read FlatPark filter ${WORKDIR}/missing.filter for org.example.App"* ]]
}

@test "a non-HTTP Flathub curl error reports a lookup failure, not missing app" {
    printf 'flatpak "org.example.Unreachable"\n' > "${FIXTURES}/test.Brewfile"
    MOCK_FLATPAK_FAILURES='https://flathub.org/api/v2/appstream/org.example.Unreachable' MOCK_FLATPAK_EXIT=6 run bash "${SCRIPT}" "${FIXTURES}"
    [ "${status}" -eq 1 ]
    [[ "${output}" == *"test.Brewfile:1: Flathub lookup failed for org.example.Unreachable (exit 6)"* ]]
    [[ "${output}" != *"not found on Flathub"* ]]
}

@test "default run covers the shipped Bluefin Brewfiles and their flatpaks" {
    cd "${ROOT}"
    mock_shipped_flatpark_index
    run bash "${SCRIPT}"
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"bluefin/usr/share/ublue-os/homebrew/system-flatpaks.Brewfile"* ]]
    [[ "${output}" == *"bluefin/usr/share/ublue-os/homebrew/full-desktop.Brewfile"* ]]
    [[ "${output}" == *": flatpak "* ]]
}

@test "the lists are checked weekly and a failed run raises an alert" {
    local workflow="${ROOT}/.github/workflows/validate-brewfiles.yaml"
    grep -qE '^  schedule:$' "${workflow}"
    grep -qE '^    - cron: ' "${workflow}"
    grep -qxF 'name: Validate Brewfiles' "${workflow}"
    grep -qxF '      - "Validate Brewfiles"' "${ROOT}/.github/workflows/ci-alert.yml"
}
