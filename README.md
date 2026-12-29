# OpenCode OS (working name)

> A tiny Linux image that boots straight into OpenCode. No login screen. No desktop. Nothing else.

**Status: day 0 — spike.** Nothing boots yet. This repo starts with the first bring-up: get stock Alpine running in QEMU on Apple Silicon, auto-login, and land in the OpenCode TUI.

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

- [ ] Day 1: stock Alpine arm64 boots in QEMU on Apple Silicon
- [ ] Auto-login → `opencode` runs in tty1 → TUI on screen
- [ ] `make build`, `make run`, `make reset`
- [ ] State disk separate from the OS image
- [ ] Boot splash with `booted in Xs · Y MB`
- [ ] 25-second demo + write-up

## Requirements

- Apple Silicon Mac, macOS 15+
- QEMU (`brew install qemu`)

## Day 1 plan

See [docs/PLAN.md](docs/PLAN.md).
