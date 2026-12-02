# vim: set ft=make :
# These are recipes that are generic and should be available in bluefin, aurora,
# bluefin-lts, and dakota

# Toggle LUKS auto-unlock via TPM2
[group('System')]
toggle-tpm2:
    @/usr/bin/luks-tpm2-autounlock

# Run the Hive contributor worker in an isolated podman container
[group('System')]
contribute:
    #!/usr/bin/bash
    set -euo pipefail

    IMAGE="${HIVE_CONTRIBUTE_IMAGE:-ghcr.io/projectbluefin/contribute:stable}"
    HUB="${HIVE_CONTRIBUTE_HUB:-wss://hosted-projectbluefin-knuckle-gjvq.hive.hivecommons.dev/api/contribute/ws}"
    MEMORY="${HIVE_CONTRIBUTE_MEMORY:-4g}"
    CPUS="${HIVE_CONTRIBUTE_CPUS:-2}"
    REGISTRATION="${HIVE_CONTRIBUTE_REGISTRATION:-${HOME}/.config/hive/contributor.env}"
    STATE_VOLUME="hive-contribute-$(printf '%s' "${HUB}" | sha256sum | cut -c1-8)"

    if ! command -v podman &>/dev/null; then
        echo "contribute: podman is required to run the Hive contributor appliance." >&2
        exit 127
    fi

    # Two-tier isolation: prefer a hardware-isolated krun microVM, warn and fall
    # back to a standard rootless podman container when it is unavailable. This
    # is a per-image capability check, never a hard requirement — an unusable
    # image must still be able to run the worker, only with a weaker boundary.
    RUNTIME_ARGS=()
    if podman --runtime=krun info &>/dev/null && [[ -r /dev/kvm && -w /dev/kvm ]]; then
        RUNTIME_ARGS+=(--runtime=krun)
        echo "contribute: using the krun KVM microVM runtime (hardware isolation)."
    else
        echo "contribute: WARNING — krun/gVisor hardware isolation is not available on this image; running with the standard podman container boundary only." >&2
    fi

    if [[ ! -f "${REGISTRATION}" ]]; then
        echo "contribute: no Hive registration at ${REGISTRATION}." >&2
        echo "contribute: register this machine first — see https://github.com/projectbluefin/contribute#configuration" >&2
        exit 1
    fi

    GH_TOKEN_VALUE="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
    if [[ -z "${GH_TOKEN_VALUE}" ]] && command -v gh &>/dev/null; then
        GH_TOKEN_VALUE="$(gh auth token --hostname github.com 2>/dev/null || true)"
    fi

    # Provenance: verify the build-provenance attestation of the exact digest
    # pulled, then launch that same digest-pinned ref with --pull=never so a
    # concurrent local retag or pull cannot swap the image between check and
    # run. Only ghcr.io/projectbluefin/* refs can be verified; a host with gh
    # fails closed on verification failure. Whenever provenance is not verified
    # (missing gh, non-projectbluefin image, or HIVE_CONTRIBUTE_NO_VERIFY=1),
    # GH_TOKEN is NOT forwarded into the container unless both
    # HIVE_CONTRIBUTE_NO_VERIFY=1 and HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1
    # are set.
    podman pull --quiet "${IMAGE}" >/dev/null
    VERIFY_REF="${IMAGE}"
    DIGEST="$(podman image inspect --format '{{{{.Digest}}' "${IMAGE}" 2>/dev/null || true)"
    if [[ "${DIGEST}" =~ ^sha256:[0-9a-f]+$ ]]; then
        REPO="${IMAGE%%@*}"
        if [[ "${REPO##*/}" == *:* ]]; then
            REPO="${REPO%:*}"
        fi
        VERIFY_REF="${REPO}@${DIGEST}"
    fi
    PROVENANCE_VERIFIED=0
    if [[ "${VERIFY_REF}" == ghcr.io/projectbluefin/* ]]; then
        SIGNER="${VERIFY_REF%%@*}"
        SIGNER="${SIGNER%:*}"
        SIGNER="${SIGNER#ghcr.io/}"
        if [[ "${HIVE_CONTRIBUTE_NO_VERIFY:-0}" == 1 ]]; then
            echo "contribute: HIVE_CONTRIBUTE_NO_VERIFY=1: launching ${VERIFY_REF} WITHOUT provenance verification." >&2
        elif ! command -v gh &>/dev/null; then
            echo "contribute: gh is unavailable; launching ${VERIFY_REF} WITHOUT provenance verification. Install gh (brew install gh) to verify provenance." >&2
        elif [[ ! "${VERIFY_REF}" =~ @sha256:[0-9a-f]+$ ]]; then
            echo "contribute: could not resolve the pulled digest of ${IMAGE}; refusing to launch an unpinned image." >&2
            exit 1
        elif ! VERIFY_OUTPUT="$(gh attestation verify "oci://${VERIFY_REF}" --repo "${SIGNER}" 2>&1)"; then
            echo "${VERIFY_OUTPUT}" >&2
            echo "contribute: build-provenance verification failed for ${VERIFY_REF}; refusing to launch. If Sigstore or the GitHub API is down and you accept the risk, rerun with HIVE_CONTRIBUTE_NO_VERIFY=1 (which also drops GH_TOKEN unless HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1 is set)." >&2
            exit 1
        else
            PROVENANCE_VERIFIED=1
            echo "contribute: build provenance verified: ${VERIFY_REF}"
        fi
    else
        echo "contribute: ${VERIFY_REF} is outside ghcr.io/projectbluefin/*; launching WITHOUT provenance verification." >&2
    fi

    ARGS=(
        podman run --pull=never "${RUNTIME_ARGS[@]}" --rm --interactive --tty
        --userns "keep-id:uid=65532,gid=65532"
        --volume "${STATE_VOLUME}:/home/hive:rw"
        --volume "${REGISTRATION}:/home/hive/.config/hive/contributor.env:ro,z"
        --env "HIVE_HUB=${HUB}"
        --env "TERM=${TERM:-xterm-256color}"
        --env "COLORTERM=${COLORTERM:-truecolor}"
    )

    # Enforced resource ceiling — never optional. --memory-swap pinned to
    # --memory keeps a runaway worker from spilling into host swap.
    ARGS+=(--memory "${MEMORY}" --memory-swap "${MEMORY}" --cpus "${CPUS}")

    # Only forward the GitHub token after provenance has been verified, unless
    # the user explicitly opts in with both HIVE_CONTRIBUTE_NO_VERIFY=1 and
    # HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1.
    # By name only: podman reads the value from this process's environment,
    # so the token never appears in podman's argv (visible in ps).
    if [[ -n "${GH_TOKEN_VALUE}" ]]; then
        if [[ "${PROVENANCE_VERIFIED}" == 1 ]]; then
            export GH_TOKEN="${GH_TOKEN_VALUE}"
            ARGS+=(--env GH_TOKEN)
        elif [[ "${HIVE_CONTRIBUTE_NO_VERIFY:-0}" == 1 && "${HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN:-0}" == 1 ]]; then
            echo "contribute: WARNING — HIVE_CONTRIBUTE_NO_VERIFY=1 and HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1: forwarding GH_TOKEN to unverified image ${VERIFY_REF}." >&2
            export GH_TOKEN="${GH_TOKEN_VALUE}"
            ARGS+=(--env GH_TOKEN)
        else
            echo "contribute: provenance was not verified for ${VERIFY_REF}; not forwarding GH_TOKEN. To accept the risk, set both HIVE_CONTRIBUTE_NO_VERIFY=1 and HIVE_CONTRIBUTE_ALLOW_UNVERIFIED_TOKEN=1." >&2
            unset GH_TOKEN GITHUB_TOKEN
        fi
    fi

    ARGS+=("${VERIFY_REF}")

    echo "contribute: hive ${HUB}"
    exec "${ARGS[@]}"

# Factory reset this device (experimental)
[group('System')]
powerwash:
    #!/usr/bin/bash
    FIRST_CONFIRMATION=$(gum choose --header='Warning: This is an experimental feature that will reset this device to its factory state.' "No" "Yes - wipe this machine")
    if [[ "$FIRST_CONFIRMATION" != "Yes - wipe this machine" ]]; then
        echo "Powerwash cancelled."
        exit 0
    fi
    SECOND_CONFIRMATION=$(gum choose --header='Are you sure?' "No" "Yes - wipe this machine")
    if [[ "$SECOND_CONFIRMATION" != "Yes - wipe this machine" ]]; then
        echo "Powerwash cancelled."
        exit 0
    fi
    sudo bootc install reset --experimental
