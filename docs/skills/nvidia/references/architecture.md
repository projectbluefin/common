# NVIDIA — Architecture and Per-Repo Code Locations

Part of [nvidia](../SKILL.md) — CDI architecture detail, what not to install, rootless config, SELinux notes, and per-repo code locations.

---

## CDI is the architecture — not OCI hooks

Container GPU access uses **CDI (Container Device Interface)**, not the legacy nvidia OCI hook. This is the correct approach for bootc/immutable/rootless systems.

### How CDI works on bluefin

1. `nvidia-container-toolkit-base` ships two binaries: `nvidia-ctk` and `nvidia-cdi-hook`
2. `nvidia-cdi-refresh.service` runs `nvidia-ctk cdi generate` at boot → writes `/var/run/cdi/nvidia.yaml`
3. `nvidia-cdi-refresh.path` watches `/lib/modules/*/modules.dep` and `/usr/bin/nvidia-ctk`;
   triggers the service on driver or toolkit changes
4. The systemd preset (`80-nvidia-container-toolkit.preset`) enables both units at first boot
5. Podman v4.1.0+ speaks CDI natively: `podman run --device nvidia.com/gpu=all --security-opt=label=disable ...`

The CDI spec lives at `/var/run/cdi/nvidia.yaml` — this is tmpfs (ephemeral). It is
regenerated on every boot by the service. Do not try to bake it into the image.

### What NOT to install

Do **not** install:
- `nvidia-container-runtime` — the legacy OCI runtime wrapper; not needed with CDI
- `libnvidia-container1` / `libnvidia-container-tools` — used only by the OCI hook path
- `nvidia-container-toolkit` (full package) — pulls in the OCI hook; use `-base` variant
- The OCI hook file `/usr/share/containers/oci/hooks.d/oci-nvidia-hook.json` — conflicts with CDI

Dakota's `nvidia-container-toolkit.bst` is explicit: *"We do not ship nvidia-container-runtime
or libnvidia-container."* Follow that lead in all repos.

### Rootless config

After installing `nvidia-container-toolkit-base`, run:
```bash
nvidia-ctk config --set nvidia-container-cli.no-cgroups --in-place
```
This writes to `/etc/nvidia-container-runtime/config.toml`. Without it, rootless Podman
containers fail to access GPUs because bootc does not use cgroup device delegation.

---

## Per-repo: where nvidia code lives

### `projectbluefin/dakota`

Dakota uses BuildStream. Every nvidia component is a `.bst` element:

```
elements/bluefin-nvidia/
  deps.bst                         # stack: pulls all nvidia deps
  nvidia-drivers.bst               # .run installer → open kmod, Turing+ only
  nvidia-container-toolkit.bst     # builds nvidia-ctk + nvidia-cdi-hook from source
  nvidia-container-toolkit-preset.bst  # systemd preset enabling cdi-refresh units
  egl-external-platform.bst
  nvidia-egl-wayland.bst
  nvidia-kargs.bst
  nvidia-modprobe-config.bst
```

To bump the toolkit version in dakota: change `ref:` in `nvidia-container-toolkit.bst`
to the new tagged commit SHA. To bump the driver: change `url`, `ref` (sha256), and
`nvidia-version` in `nvidia-drivers.bst`.

---

## SELinux and CDI

Running NGC containers requires `--security-opt=label=disable` with Podman + CDI.
This is documented in NVIDIA's own CDI guide and is expected behavior — SELinux labels
on `/dev/nvidia*` and the driver lib mounts conflict with the default container label.

A proper SELinux policy module for nvidia CDI devices is a future improvement.
