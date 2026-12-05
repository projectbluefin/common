#!/usr/bin/env bats
# Regression coverage for distro recipe precedence in the ujust entry file.

@test "distro recipes override common recipes through the entry import" {
    local workdir entry common shared distro
    workdir="$(mktemp -d)"
    entry="${workdir}/00-entry.just"
    common="${workdir}/00-common.just"
    shared="${workdir}/shared.just"
    distro="${workdir}/90-distro.just"
    trap 'rm -rf "${workdir}"' EXIT

    cat > "${entry}" <<EOF
set allow-duplicate-recipes
set ignore-comments
import? "${distro}"
import "${common}"
EOF
    cat > "${common}" <<'EOF'
import "shared.just"
EOF
    cat > "${shared}" <<'EOF'
shared-command:
    @echo common
EOF
    cat > "${distro}" <<'EOF'
shared-command:
    @echo distro
EOF

    run just --justfile "${entry}" shared-command

    [ "${status}" -eq 0 ]
    [ "${output}" = "distro" ]
}
