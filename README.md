# OpenCode OS (working name)

> A tiny Linux image that boots straight into OpenCode. No login screen. No desktop. Nothing else.

**Status: Phase 2 complete.** `make build` (or `./opencode-os build`) builds a **~184 MB** immutable Alpine 3.25 (aarch64) squashfs image with OpenCode v2.7.0 and a minimal coding toolkit baked in (no Docker, no `sudo`). `./opencode-os ./my-repo` direct-boots the Linux kernel in QEMU (Apple Silicon HVF), mounts only that repo at `/workspace` via `virtio-9p`, passes LLM API keys securely via an ephemeral read-only 9p file, and lands in the OpenCode TUI in **~3 seconds** with a separate persistent state disk.

## Quickstart

```sh
brew install qemu
./opencode-os build         # ~1–2m, produces build/out/{vmlinuz,initramfs,rootfs.sqsh} (~184 MB)
./opencode-os ./my-repo     # ~3s from power-on to OpenCode TUI (Ctrl+C twice to quit & power off)
```

Other commands:

```sh
./opencode-os --ephemeral ./my-repo          # tmpfs /home/agent (nothing persisted)
./opencode-os -e ANTHROPIC_API_KEY ./my-repo # pass an extra env var (KEY or KEY=VAL)
./opencode-os --no-env ./my-repo             # disable automatic API key pass-through
./opencode-os shell ./my-repo                # drop into a shell inside the VM (escape hatch)
./opencode-os reset                          # wipe build/state.img so next boot starts factory-clean

make run WORKDIR=./my-repo                   # equivalent Make targets (run, shell, ephemeral)
make reset                                   # wipe build/state.img
make clean                                   # remove built artifacts (keeps download cache)
```

Env overrides for `run` / `opencode-os`: `MEM=2048` (MB), `CPUS=2`, `STATE_SIZE=2G`.

## Architecture

- **Direct kernel boot** (`-kernel vmlinuz -initrd initramfs`) on QEMU `virt` + Apple Hypervisor Framework (`-accel hvf -cpu host`) — skips UEFI and GRUB (~0.4s to PID 1).
- **Immutable rootfs (`rootfs.sqsh`):** zstd-compressed squashfs mounted `ro` with QEMU `readonly=on`, containing OpenCode and a minimal coding toolkit (`git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `openssh-client`). Even root inside the VM cannot mutate the OS image.
- **Minimal PID 1 ([scripts/guest/opencode-init](scripts/guest/opencode-init)):** brings up loopback + static QEMU user-net (`10.0.2.15`), mounts `/dev/vdb` at `/home/agent` (auto-formatting on first boot), mounts the host repo at `/workspace` (when provided), imports env vars from the read-only 9p env mount, drops to non-root user `agent`, and runs `opencode --standalone`. Cleanly unmounts state and powers off on exit.
- **Single-repo sandbox (`virtio-9p`):** `./opencode-os ./my-repo` exposes only that directory at `/workspace` inside the guest — the rest of your host filesystem stays unreachable.
- **API key & env pass-through:** common LLM API keys (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GEMINI_API_KEY`, etc.) are forwarded automatically when set on the host, plus explicit `-e KEY[=VAL]` overrides or `--no-env` to opt out. Secrets are passed via an ephemeral read-only 9p file — never on the kernel command line.
- **Separate state disk (`build/state.img`):** writable `ext4` volume mounted at `/home/agent` for auth, config, and OpenCode sessions. `./opencode-os reset` / `make reset` deletes it cleanly.

## What it's not

- Not a new kernel — a preconfigured Linux appliance with one job.
- Not a desktop or browser VM — pure terminal TUI over the QEMU serial console.
- Not a product yet.

## Roadmap

- [x] Day 1: stock Alpine arm64 boots in QEMU on Apple Silicon + OpenCode TUI launches
- [x] Phase 1: unattended `make build` -> immutable ~172 MB squashfs image (no Docker / no `sudo`)
- [x] Phase 1: direct kernel boot (~3s) -> auto-launch `opencode` as non-root `agent`
- [x] Phase 1: separate state disk (`build/state.img`), `make run`, `make reset`, `make shell`, `make ephemeral`
- [x] Phase 2: single-repo mount (`./opencode-os ./my-repo` via `virtio-9p` into `/workspace`)
- [x] Phase 2: minimal coding toolkit (`git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `openssh-client`) + API key pass-through
- [ ] Phase 3: port forwarding, live terminal resize (`SIGWINCH`), boot splash + 25-second demo

## Requirements

- Apple Silicon Mac, macOS 15+
- QEMU (`brew install qemu`)
- Python 3 (built into macOS)

## Docs

- [docs/DAY1.md](docs/DAY1.md) — Day 1 spike notes and gotchas
- [docs/PLAN.md](docs/PLAN.md) — initial spike plan
