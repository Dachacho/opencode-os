# opencode-os

A ~198 MB Alpine Linux image that boots straight into OpenCode in ~2.5s on Apple Silicon. No login screen, no desktop, nothing else.

![demo](docs/demo.gif)

## Usage

```sh
brew install qemu
./opencode-os build              # ~1-2m, outputs build/out/{vmlinuz,initramfs,rootfs.sqsh}
./opencode-os .                  # mount cwd at /workspace, launch OpenCode (Ctrl+C twice to quit)

./opencode-os -p 3000 .          # forward guest :3000 -> localhost:3000 (or HOST:GUEST, repeatable)
./opencode-os -c .               # resume last session
./opencode-os -s <id> .          # resume a specific session
./opencode-os --ephemeral .      # tmpfs /home/agent, persist nothing
./opencode-os --no-env .         # skip automatic host API key forwarding
./opencode-os -e KEY=VAL .       # forward an extra env var (KEY or KEY=VAL, repeatable)
./opencode-os . -- <args...>     # pass extra args to opencode
./opencode-os shell .            # drop into a shell instead of OpenCode
./opencode-os reset              # wipe build/state.img
```

Run `make install` to symlink it into `/usr/local/bin` (override with `BINDIR=~/.local/bin`), then launch from anywhere as `opencode-os .`. Runtime env overrides: `MEM=2048`, `CPUS=2`, `STATE_SIZE=2G`, `PORTS=3000`, `VERBOSE=1`.

## How it works

QEMU `virt` with Apple HVF boots `vmlinuz` and `initramfs` directly (no UEFI, no GRUB), reaching userspace in ~0.2s and the OpenCode TUI in ~2.5s. Running `build` spins up an ephemeral Alpine VM (no Docker, no `sudo`) to pack OpenCode along with `git`, `ripgrep`, `fd`, `jq`, `curl`, `bash`, `ssh`, and `python3` into a read-only zstd squashfs (~198 MB).

PID 1 is a ~200-line shell script ([scripts/guest/opencode-init](scripts/guest/opencode-init)). It configures static QEMU slirp networking (`10.0.2.15/24`, no DHCP delay), mounts `build/state.img` at `/home/agent` (auto-formatted ext4 on first boot), mounts the directory you pass at `/workspace` over `virtio-9p` with your host UID so edited files keep your ownership, reads forwarded API keys and args from a temporary `0600` read-only 9p share (never `/proc/cmdline`) before unmounting it, and forwards terminal `SIGWINCH` resizes over `virtio-serial`. On exit it unmounts and calls `poweroff -f`.

## Caveats

- Apple Silicon macOS (15+) and QEMU only (`python3` is built into macOS).
- QEMU user-net and `virtio-9p` keep an agent scoped to one repo instead of your whole Mac, not a hardened sandbox for hostile code.
