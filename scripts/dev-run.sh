#!/usr/bin/env bash
# One-command dev test: boot Alpine in QEMU and land in the OpenCode TUI.
# Usage: ./scripts/dev-run.sh   (quit OpenCode with Ctrl+C twice -> VM powers off)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
B="$ROOT/build"
mkdir -p "$B"

command -v qemu-system-aarch64 >/dev/null || { echo "missing qemu: brew install qemu"; exit 1; }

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

STARTED_HTTP=0
if ! curl -fsS -o /dev/null http://127.0.0.1:8765/"$(basename "$TGZ")" 2>/dev/null; then
  (cd "$B" && python3 -m http.server 8765 --bind 0.0.0.0 >http.log 2>&1 & echo $! >http.pid)
  STARTED_HTTP=1
  sleep 1
fi
cleanup() {
  if [ "$STARTED_HTTP" = "1" ] && [ -f "$B/http.pid" ]; then
    kill "$(cat "$B/http.pid")" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [ -t 0 ]; then
  read -r rows cols <<<"$(stty size 2>/dev/null || echo '40 120')"
else
  rows=40; cols=120
fi
export ROWS="$rows" COLS="$cols"
/usr/bin/expect "$ROOT/scripts/dev-tui.exp"
