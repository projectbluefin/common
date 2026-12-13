# Supply Chain — Current State and Artifact Verification

Part of [release-promotion](../SKILL.md) — Supply chain tooling status, required permissions for `sign-and-publish`, and commands to verify cosign signatures, SBOM, and GitHub attestations.

---

## Supply chain — current state and planned improvements

> **Note:** Supply chain tooling for this repo is being centralized. Do not add inline signing, SBOM, or scanning logic to `build.yml`. All of that belongs in `projectbluefin/actions`.

| Practice | Current state | Tracking |
|---|---|---|
| OCI image signing | ✅ Keyless OIDC — live as of 2026-06-11 ([common#595](https://github.com/projectbluefin/common/issues/595)) | `SIGNING_SECRET` removed — do not reference in new workflows |
| SBOM | ✅ syft — bundled in `sign-and-publish` composite action | — |
| SLSA L2 provenance | ✅ GitHub Actions attestation — bundled in `sign-and-publish` | — |
| CVE scanning | ✅ Trivy gate — bundled in `sign-and-publish` | — |
| Changelog quality | ✅ `git-cliff` — live as of [common#592](https://github.com/projectbluefin/common/pull/592) | — |

### Keyless signing — required permissions

`sign-and-publish` composite action requires these permissions on the calling job:

```yaml
permissions:
  id-token: write        # OIDC token for keyless signing
  attestations: write    # GitHub SLSA L2 attestation
  packages: write        # push to GHCR
  security-events: write # Trivy CVE gate upload
```

Do **not** add `SIGNING_SECRET` to new workflows — keyless OIDC has replaced it.

---

## Verifying a published artifact

### Verify cosign signature (keyless, since 2026-06-11)

```bash
cosign verify --new-bundle-format=false \
  --certificate-identity 'https://github.com/projectbluefin/common/.github/workflows/build.yml@refs/heads/main' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/projectbluefin/common:latest
```

`--new-bundle-format=false` is needed with cosign v3: the images carry the older signature format. The repo-root `cosign.pub` is the retired pre-2026-06-11 key. It only verifies images signed before that date and fails on current ones.

### Verify GitHub attestation (live — keyless, as of common#595)

```bash
gh attestation verify \
  oci://ghcr.io/projectbluefin/common:latest \
  --repo projectbluefin/common
```

### Verify SBOM attachment

```bash
# List attached referrers (SBOM, signatures, attestations)
oras discover ghcr.io/projectbluefin/common:latest

# Pull and verify the SBOM (SPDX 2.3, keyless)
cosign verify-attestation \
  --type https://spdx.dev/Document/v2.3 \
  --certificate-identity 'https://github.com/projectbluefin/common/.github/workflows/build.yml@refs/heads/main' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  ghcr.io/projectbluefin/common:latest | jq -r .payload | base64 -d | jq .
```

The SBOM attestation uses cosign's new bundle format, so unlike the signature check above it must NOT be given `--new-bundle-format=false`. The image carries an SPDX 2.3 SBOM, not CycloneDX.
