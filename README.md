# OpenCode OS (working name)

> A tiny Linux image that boots straight into OpenCode. No login screen. No desktop. Nothing else.

**Status: day 1 — spike works.** Stock Alpine 3.25.1 (aarch64) boots in QEMU 11.2 on Apple Silicon with UEFI, root auto-logs in on the serial console, and **OpenCode v2.7.0's TUI launches inside it**. Not baked into an image yet — it's still the live ISO + manual/scripted install. See [docs/DAY1.md](docs/DAY1.md).

## What it is

- A ~200 MB bootable Linux image (Alpine) that goes from power-on to the OpenCode TUI in a few seconds.
- Runs as a VM on your Mac: `make run` → QEMU window (or your terminal) → OpenCode.
- Two disks: a read-only OS image and a small state disk (keys, sessions, repos). `make reset` wipes state and reboots clean.
- v0 has no browser and no desktop.

## What it's not

- Not a new kernel — a preconfigured Linux with one job.
- Not t3os — that is a headless Ubuntu fleet OS for spare x86 mini-PCs (Claude Code / Codex / T3 Code). This is an interactive, tiny, OpenCode-only appliance for your Mac.
- Not a product yet.

## Roadmap

- [x] Day 1: stock Alpine arm64 boots in QEMU on Apple Silicon
- [x] `opencode` runs inside → TUI launches on the serial console (manual + scripted bring-up)
- [ ] Auto-login → `opencode` starts automatically in tty1
- [ ] Persistent disk image with OpenCode baked in (no live-ISO install each boot)
- [ ] `make build`, `make run`, `make reset`
- [ ] State disk separate from the OS image
- [ ] Boot splash with `booted in Xs · Y MB`
- [ ] 25-second demo + write-up

## Requirements

- Apple Silicon Mac, macOS 15+
- QEMU (`brew install qemu`)

## Day 1 plan

See [docs/PLAN.md](docs/PLAN.md).
