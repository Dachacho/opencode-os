#!/usr/bin/env bash
# One-command dev test: boot Alpine in QEMU and land in the OpenCode TUI.
# Usage: ./scripts/dev-run.sh   (quit OpenCode with Ctrl+C twice -> VM powers off)
# Set VERBOSE=1 to print full UEFI/Alpine boot logs.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
B="$ROOT/build"
mkdir -p "$B"

command -v qemu-system-aarch64 >/dev/null || { echo "missing qemu: brew install qemu"; exit 1; }
command -v python3 >/dev/null || { echo "missing python3"; exit 1; }

QEMU_SHARE="$(brew --prefix qemu 2>/dev/null || echo /opt/homebrew)/share/qemu"
[ -f "$B/efi-vars.fd" ] || cp "$QEMU_SHARE/edk2-aarch64-vars.fd" "$B/efi-vars.fd"

ISO="$B/alpine-virt-3.25.1-aarch64.iso"
if [ ! -f "$ISO" ]; then
  echo "downloading Alpine 3.25.1 virt ISO..."
  curl -fL --progress-bar -o "$ISO" https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64/alpine-virt-3.25.1-aarch64.iso
fi

TGZ="$B/opencode-linux-arm64-musl.tar.gz"
if [ ! -f "$TGZ" ]; then
  echo "downloading OpenCode v2.7.0 arm64 musl tarball..."
  curl -fL --progress-bar -o "$TGZ" https://github.com/anomalyco/opencode/releases/download/v2.7.0/opencode-linux-arm64-musl.tar.gz
fi

export QEMU_SHARE
exec python3 "$ROOT/scripts/dev-tui.py"
