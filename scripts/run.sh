#!/usr/bin/env bash
# Boot the baked OpenCode OS image directly via QEMU (HVF) — no UEFI, no GRUB.
# Usage:
#   ./scripts/run.sh              # boot straight into OpenCode with persistent state disk
#   ./scripts/run.sh --shell      # boot into a shell inside the VM (escape hatch)
#   ./scripts/run.sh --ephemeral  # boot with tmpfs /home/agent (no state persisted)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/build/out"
STATE_IMG="${STATE_IMG:-$ROOT/build/state.img}"
STATE_SIZE="${STATE_SIZE:-2G}"
MEM="${MEM:-2048}"
CPUS="${CPUS:-2}"

SHELL_MODE=0
EPHEMERAL=0
for arg in "$@"; do
  case "$arg" in
    --shell) SHELL_MODE=1 ;;
    --ephemeral) EPHEMERAL=1 ;;
    -h|--help)
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

command -v qemu-system-aarch64 >/dev/null || { echo "missing qemu: brew install qemu" >&2; exit 1; }

for f in vmlinuz initramfs rootfs.sqsh; do
  if [ ! -f "$OUT/$f" ]; then
    echo "missing $OUT/$f — run 'make build' first" >&2
    exit 1
  fi
done

ROWS=40
COLS=120
if [ -t 0 ]; then
  read -r r c <<<"$(stty size 2>/dev/null || echo '40 120')"
  if [ "${r:-0}" -gt 0 ] 2>/dev/null && [ "${c:-0}" -gt 0 ] 2>/dev/null; then
    ROWS="$r"
    COLS="$c"
  fi
fi

CMDLINE="console=ttyAMA0 root=/dev/vda rootfstype=squashfs ro quiet init=/sbin/opencode-init opencode.rows=${ROWS} opencode.cols=${COLS}"
if [ "$SHELL_MODE" = "1" ]; then
  CMDLINE="${CMDLINE} opencode.shell=1"
fi

STATE_ARGS=()
if [ "$EPHEMERAL" = "0" ]; then
  if [ ! -f "$STATE_IMG" ]; then
    mkdir -p "$(dirname "$STATE_IMG")"
    qemu-img create -q -f raw "$STATE_IMG" "$STATE_SIZE"
  fi
  STATE_ARGS=(-drive "file=$STATE_IMG,format=raw,if=virtio")
fi

exec qemu-system-aarch64 \
  -M virt \
  -accel hvf \
  -cpu host \
  -m "$MEM" \
  -smp "$CPUS" \
  -kernel "$OUT/vmlinuz" \
  -initrd "$OUT/initramfs" \
  -append "$CMDLINE" \
  -drive "file=$OUT/rootfs.sqsh,format=raw,if=virtio,readonly=on" \
  ${STATE_ARGS[@]+"${STATE_ARGS[@]}"} \
  -nic user,model=virtio-net-pci \
  -nographic
