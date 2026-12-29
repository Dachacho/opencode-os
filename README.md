# OpenCode OS (working name)

> A tiny Linux image that boots straight into OpenCode. No login screen. No desktop. Nothing else.

**Status: Phase 1 complete.** `make build` builds a **~172 MB** immutable Alpine 3.25 (aarch64) squashfs image with OpenCode v2.7.0 baked in (no Docker, no `sudo`). `make run` direct-boots the Linux kernel in QEMU (Apple Silicon HVF) and lands in the OpenCode TUI in **~3 seconds** with a separate persistent state disk.

## Quickstart

```sh
brew install qemu
make build   # ~50s, produces build/out/{vmlinuz,initramfs,rootfs.sqsh} (~172 MB)
make run     # ~3s from power-on to OpenCode TUI (Ctrl+C twice to quit & power off)
```

Other commands:

```sh
make reset      # wipe build/state.img so the next boot starts factory-clean
make ephemeral  # boot with tmpfs /home/agent (nothing persisted)
make shell      # drop into a shell inside the VM (escape hatch)
make clean      # remove built artifacts (keeps downloaded ISO/tarball cache)
```

Env overrides for `make run`: `MEM=2048` (MB), `CPUS=2`, `STATE_SIZE=2G`.

## Architecture

- **Direct kernel boot** (`-kernel vmlinuz -initrd initramfs`) on QEMU `virt` + Apple Hypervisor Framework (`-accel hvf -cpu host`) — skips UEFI and GRUB (~0.4s to PID 1).
- **Immutable rootfs (`rootfs.sqsh`):** zstd-compressed squashfs mounted `ro` with QEMU `readonly=on`. Even root inside the VM cannot mutate the OS image.
- **Minimal PID 1 ([scripts/guest/opencode-init](scripts/guest/opencode-init)):** brings up loopback + static QEMU user-net (`10.0.2.15`), mounts `/dev/vdb` at `/home/agent` (auto-formatting on first boot), drops to non-root user `agent`, and runs `opencode --standalone`. Cleanly unmounts state and powers off on exit.
- **Separate state disk (`build/state.img`):** writable `ext4` volume mounted at `/home/agent` for auth, config, and OpenCode sessions. `make reset` deletes it cleanly.

## What it's not

- Not a new kernel — a preconfigured Linux appliance with one job.
- Not a desktop or browser VM — pure terminal TUI over the QEMU serial console.
- Not a product yet.

## Roadmap

- [x] Day 1: stock Alpine arm64 boots in QEMU on Apple Silicon + OpenCode TUI launches
- [x] Phase 1: unattended `make build` -> immutable ~172 MB squashfs image (no Docker / no `sudo`)
- [x] Phase 1: direct kernel boot (~3s) -> auto-launch `opencode` as non-root `agent`
- [x] Phase 1: separate state disk (`build/state.img`), `make run`, `make reset`, `make shell`, `make ephemeral`
- [ ] Phase 2: single-repo mount (`./opencode-os ./my-repo` via `virtio-9p` into `/workspace`)
- [ ] Phase 2: minimal coding toolkit (`git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `openssh-client`) + API key pass-through
- [ ] Phase 3: port forwarding, live terminal resize (`SIGWINCH`), boot splash + 25-second demo

## Requirements

- Apple Silicon Mac, macOS 15+
- QEMU (`brew install qemu`)
- Python 3 (built into macOS)

## Docs

- [docs/DAY1.md](docs/DAY1.md) — Day 1 spike notes and gotchas
- [docs/PLAN.md](docs/PLAN.md) — initial spike plan
