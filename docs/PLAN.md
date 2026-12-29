# Day 1 — get OpenCode on screen inside QEMU

Goal: boot a stock Alpine Linux arm64 VM on this Mac, auto-login, and see the OpenCode TUI.

## Steps

1. **QEMU** — `brew install qemu`; verify `qemu-system-aarch64 --version` and `qemu-img --version`.
2. **Alpine arm64 image** — grab the smallest network-bootable Alpine image for aarch64 (ISO or netboot kernel+initramfs; cloud image later for the real build).
3. **Boot it** — QEMU `virt` machine, Apple Silicon host:
   `qemu-system-aarch64 -M virt -cpu max -m 2G -smp 2 -nographic ...`
4. **Log in and install OpenCode** — inside the VM, test whether the OpenCode Linux arm64 binary runs on Alpine (musl). If it needs glibc, try `gcompat`, or switch v0 to Debian slim and shrink later.
5. **Auto-login + auto-run** — tty1 auto-login as `agent`, `.profile` execs `opencode`; Ctrl+Alt+F2 / second serial is the escape hatch.
6. **Record** — what worked, exact commands, and boot time.

## Later (not today)

- Build script: `make build` produces `opencode-os.qcow2` from a stock Alpine VM unattended.
- `state.qcow2` mounted at `/home/agent`; `make reset` deletes it.
- Splash banner with boot time and image size.
- README demo: 25-second clip from power-on to OpenCode prompt.

## Open questions

- Does OpenCode's arm64 binary run on musl (Alpine) or do we need glibc/compat?
- Best boot path for unattended image building: Alpine netboot kernel+initramfs, cloud image + cloud-init seed, or ISO install.
- How to expose the QEMU console as the Mac terminal (`-nographic`) so copy/paste works naturally.
