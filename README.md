# OpenCode OS

> A tiny Linux image that boots straight into OpenCode. No login screen. No desktop. Nothing else.

![OpenCode OS demo](docs/demo.gif)

| | |
| --- | --- |
| **Image size** | `~198 MB` (immutable Alpine 3.25 zstd squashfs + OpenCode v2.7.0 + `git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `ssh`, `python3`) |
| **Boot time** | `~0.2s` Linux kernel / `~2.5s` to interactive OpenCode TUI (QEMU HVF direct kernel boot — no UEFI, no GRUB) |
| **Host dependencies** | `qemu` + macOS built-in `python3` (no Docker, no `sudo`) |
| **Isolation** | Read-only OS disk, single-directory `virtio-9p` `/workspace` mount, separate `state.img` (`/home/agent`) |

## Quickstart

```sh
brew install qemu
./opencode-os build         # ~1–2m, builds build/out/{vmlinuz,initramfs,rootfs.sqsh}
make install                # optional: symlink opencode-os into /usr/local/bin (or BINDIR=~/.local/bin)
./opencode-os ./my-repo     # straight into the OpenCode TUI (Ctrl+C twice to quit & power off)
```

After `make install`, launch from anywhere with `opencode-os .` (remove anytime with `make uninstall`).

## Common commands

```sh
./opencode-os ./my-repo                      # mount ./my-repo at /workspace and launch OpenCode
./opencode-os -p 3000 ./my-repo              # forward guest port 3000 -> localhost:3000 (or HOST:GUEST, repeatable)
./opencode-os -c ./my-repo                   # resume the last OpenCode session
./opencode-os -s <session-id> ./my-repo      # resume a specific OpenCode session
./opencode-os --ephemeral ./my-repo          # tmpfs /home/agent (nothing persisted)
./opencode-os --no-env ./my-repo             # disable automatic API key pass-through
./opencode-os -e MY_VAR=1 ./my-repo          # pass an extra env var (KEY or KEY=VAL, repeatable)
./opencode-os ./my-repo -- <args...>         # forward extra args straight to opencode
./opencode-os shell ./my-repo                # drop into a shell inside the VM
./opencode-os reset                          # wipe build/state.img for a factory-clean boot
```

Equivalent `make` targets exist (`make build`, `make run WORKDIR=./my-repo PORTS=3000`, `make shell`, `make ephemeral`, `make reset`, `make clean`, `make install`, `make uninstall`).

Runtime env overrides: `MEM=2048` (MB), `CPUS=2`, `STATE_SIZE=2G`, `PORTS=3000`, `VERBOSE=1` (show kernel boot/shutdown logs).

## How it works

- **Direct kernel boot:** QEMU `virt` + Apple Hypervisor Framework (`-accel hvf -cpu host`) boots `vmlinuz` and `initramfs` straight into PID 1 — no UEFI, no GRUB.
- **Immutable squashfs:** `rootfs.sqsh` is zstd-compressed and attached `readonly=on`. Even root inside the VM can't mutate the OS image.
- **Minimal PID 1 ([scripts/guest/opencode-init](scripts/guest/opencode-init)):** brings up loopback and QEMU user-net, mounts `/dev/vdb` at `/home/agent` (auto-formatting on first boot), mounts `/workspace` when provided, loads forwarded env/args, shows a short boot splash, drops to non-root `agent`, and `exec`s `opencode --standalone` (with optional `-c`, `-s`, or `-- <args...>`). Cleanly unmounts and powers off on exit.
- **`virtio-9p` + host-UID matching:** only the directory you pass is exposed at `/workspace`, and the guest `agent` matches your host UID so edited files keep sane ownership.
- **Ephemeral read-only 9p secret pass-through:** common LLM API keys (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GEMINI_API_KEY`, etc.) and `-e` overrides are written to a `0600` temp file mounted read-only over 9p — never placed on the kernel command line. Use `--no-env` to opt out.
- **`virtio-serial` live resize:** host terminal `SIGWINCH` events stream over a `virtio-serial` socket so OpenCode and shells reflow cleanly as you resize your window.
- **Separate state disk (`build/state.img`):** writable `ext4` image mounted at `/home/agent` for auth, config, and sessions. Guest dev servers reach your Mac via `-p [HOST:]GUEST` (`hostfwd`).

## What it's not

- Not a new kernel — a tiny, single-purpose Linux appliance.
- Not a desktop or browser VM — pure terminal TUI over the QEMU serial console.
- Not a hardened multi-tenant sandbox (QEMU user-net + 9p is great for keeping an agent focused on one repo, not running hostile code).

## Roadmap

- [x] Day 1: stock Alpine arm64 boots in QEMU on Apple Silicon + OpenCode TUI launches
- [x] Phase 1: unattended `make build` -> immutable squashfs image (no Docker, no `sudo`)
- [x] Phase 1: direct kernel boot -> auto-launch `opencode` as non-root `agent`
- [x] Phase 1: separate state disk (`build/state.img`), `run`, `reset`, `shell`, `ephemeral`
- [x] Phase 2: single-repo mount (`./opencode-os ./my-repo` via `virtio-9p` into `/workspace`)
- [x] Phase 2: minimal coding toolkit (`git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `ssh`, `python3`) + API key pass-through
- [x] Phase 3: port forwarding (`-p [HOST:]GUEST`), live terminal resize (`SIGWINCH` via `virtio-serial`), session & arg passthrough (`-c`, `-s`, `-- <args...>`), boot splash + quiet shutdown (`VERBOSE=1`), `make install` / `make uninstall`
- [x] Phase 3: recorded demo + public-ready README

## Requirements

- Apple Silicon Mac, macOS 15+
- QEMU (`brew install qemu`)
- Python 3 (built into macOS)

## Docs

- [docs/DAY1.md](docs/DAY1.md) — Day 1 spike notes and gotchas
- [docs/PLAN.md](docs/PLAN.md) — initial spike plan
