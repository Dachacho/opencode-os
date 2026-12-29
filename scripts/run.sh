#!/usr/bin/env bash
# Boot the baked OpenCode OS image directly via QEMU (HVF) — no UEFI, no GRUB.
# Usage:
#   ./scripts/run.sh [DIR]                  # boot into OpenCode (optionally mount DIR at /workspace)
#   ./scripts/run.sh -w DIR                 # same, explicit --workspace / -w flag
#   ./scripts/run.sh --shell [DIR]          # boot into a shell inside the VM (escape hatch)
#   ./scripts/run.sh --ephemeral [DIR]      # boot with tmpfs /home/agent (no state persisted)
#   ./scripts/run.sh -e KEY[=VAL] [DIR]     # forward an env var into the guest (repeatable)
#   ./scripts/run.sh -p [HOST:]GUEST [DIR]  # forward 127.0.0.1:HOST -> guest:GUEST (repeatable)
#   ./scripts/run.sh -c|--continue [DIR]    # continue the last OpenCode session
#   ./scripts/run.sh -s|--session ID [DIR]  # resume a specific OpenCode session
#   ./scripts/run.sh --no-env [DIR]         # disable automatic host API key forwarding
#   ./scripts/run.sh [DIR] -- [ARGS...]     # pass extra arguments verbatim to OpenCode
set -euo pipefail

SHELL_MODE=0
EPHEMERAL=0
NO_ENV=0
WORKSPACE="${WORKDIR:-}"
WORKSPACE_SET=0
CLI_ENV_SPECS=()
PORT_FWDS=()
PORT_LABELS=()
OPENCODE_ARGS=()

validate_env_key() {
  local key="$1"
  if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
    echo "invalid environment variable name: $key" >&2
    exit 1
  fi
}

validate_port() {
  local p="$1"
  if [[ ! "$p" =~ ^[0-9]+$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
    echo "invalid port: $p (expected integer 1-65535)" >&2
    exit 1
  fi
}

add_port_spec() {
  local spec="$1"
  local host_p guest_p
  case "$spec" in
    *:*:*)
      echo "invalid port specification: $spec (expected PORT or HOST:GUEST)" >&2
      exit 1
      ;;
    *:*)
      host_p="${spec%%:*}"
      guest_p="${spec#*:}"
      ;;
    *)
      host_p="$spec"
      guest_p="$spec"
      ;;
  esac
  validate_port "$host_p"
  validate_port "$guest_p"
  PORT_FWDS+=("hostfwd=tcp:127.0.0.1:${host_p}-:${guest_p}")
  if [ "$host_p" = "$guest_p" ]; then
    PORT_LABELS+=("${host_p}")
  else
    PORT_LABELS+=("${host_p}->${guest_p}")
  fi
}

quote_sh_single() {
  local s="$1"
  local q="'\\''"
  printf "'%s'" "${s//\'/$q}"
}

if [ -n "${PORTS:-}" ]; then
  _old_ifs="$IFS"
  IFS=$', \t\n'
  set -f
  for _spec in $PORTS; do
    if [ -n "$_spec" ]; then
      add_port_spec "$_spec"
    fi
  done
  set +f
  IFS="$_old_ifs"
fi

while [ $# -gt 0 ]; do
  case "$1" in
    --shell)
      SHELL_MODE=1
      shift
      ;;
    --ephemeral)
      EPHEMERAL=1
      shift
      ;;
    --no-env)
      NO_ENV=1
      shift
      ;;
    -c|--continue)
      OPENCODE_ARGS+=(--continue)
      shift
      ;;
    -s|--session)
      if [ $# -lt 2 ]; then
        echo "missing session ID argument for $1" >&2
        exit 1
      fi
      OPENCODE_ARGS+=(-s "$2")
      shift 2
      ;;
    --session=*)
      _sid="${1#--session=}"
      if [ -z "$_sid" ]; then
        echo "missing session ID argument for --session=" >&2
        exit 1
      fi
      OPENCODE_ARGS+=(-s "$_sid")
      shift
      ;;
    -p|--port)
      if [ $# -lt 2 ]; then
        echo "missing port argument for $1" >&2
        exit 1
      fi
      add_port_spec "$2"
      shift 2
      ;;
    --port=*)
      add_port_spec "${1#--port=}"
      shift
      ;;
    -w|--workspace)
      if [ $# -lt 2 ]; then
        echo "missing directory argument for $1" >&2
        exit 1
      fi
      WORKSPACE="$2"
      WORKSPACE_SET=1
      shift 2
      ;;
    --workspace=*)
      WORKSPACE="${1#--workspace=}"
      WORKSPACE_SET=1
      shift
      ;;
    -e|--env)
      if [ $# -lt 2 ]; then
        echo "missing KEY[=VAL] argument for $1" >&2
        exit 1
      fi
      CLI_ENV_SPECS+=("$2")
      shift 2
      ;;
    --env=*)
      CLI_ENV_SPECS+=("${1#--env=}")
      shift
      ;;
    -h|--help)
      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    --)
      shift
      while [ $# -gt 0 ]; do
        OPENCODE_ARGS+=("$1")
        shift
      done
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      exit 1
      ;;
    *)
      if [ "$WORKSPACE_SET" = "1" ]; then
        echo "multiple workspace directories specified: $WORKSPACE and $1" >&2
        exit 1
      fi
      WORKSPACE="$1"
      WORKSPACE_SET=1
      shift
      ;;
  esac
done

# Resolve workspace relative to caller's cwd before changing directory
WORKSPACE_ABS=""
if [ -n "$WORKSPACE" ]; then
  if [ ! -d "$WORKSPACE" ]; then
    echo "workspace directory does not exist: $WORKSPACE" >&2
    exit 1
  fi
  WORKSPACE_ABS="$(cd "$WORKSPACE" && pwd)"
fi

cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="$ROOT/build/out"
STATE_IMG="${STATE_IMG:-$ROOT/build/state.img}"
STATE_SIZE="${STATE_SIZE:-2G}"
MEM="${MEM:-2048}"
CPUS="${CPUS:-2}"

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

IMG_BYTES=$((
  $(wc -c < "$OUT/vmlinuz" | tr -d ' ') +
  $(wc -c < "$OUT/initramfs" | tr -d ' ') +
  $(wc -c < "$OUT/rootfs.sqsh" | tr -d ' ')
))
IMG_MB=$(( (IMG_BYTES + 524288) / 1048576 ))

CONSOLE_ARG="console=tty0"
if [ "${VERBOSE:-0}" = "1" ]; then
  CONSOLE_ARG="console=ttyAMA0"
fi

CMDLINE="${CONSOLE_ARG} root=/dev/vda rootfstype=squashfs ro quiet init=/sbin/opencode-init opencode.rows=${ROWS} opencode.cols=${COLS} opencode.size=${IMG_MB}MB"
if [ "$SHELL_MODE" = "1" ]; then
  CMDLINE="${CMDLINE} opencode.shell=1"
fi

if [ "${#PORT_LABELS[@]}" -gt 0 ]; then
  _old_ifs="$IFS"
  IFS=,
  PORTS_SUMMARY="${PORT_LABELS[*]}"
  IFS="$_old_ifs"
  CMDLINE="${CMDLINE} opencode.ports=${PORTS_SUMMARY}"
fi

STATE_ARGS=()
if [ "$EPHEMERAL" = "0" ]; then
  if [ ! -f "$STATE_IMG" ]; then
    mkdir -p "$(dirname "$STATE_IMG")"
    qemu-img create -q -f raw "$STATE_IMG" "$STATE_SIZE"
  fi
  STATE_ARGS=(-drive "file=$STATE_IMG,format=raw,if=virtio")
fi

VIRTFS_ARGS=()
if [ -n "$WORKSPACE_ABS" ]; then
  WORKSPACE_OPT_PATH="${WORKSPACE_ABS//,/,,}"
  VIRTFS_ARGS+=(-virtfs "local,path=${WORKSPACE_OPT_PATH},mount_tag=workspace,security_model=none,multidevs=remap")
  CMDLINE="${CMDLINE} opencode.workspace=1 opencode.uid=$(id -u)"
  REPO_NAME="$(basename "$WORKSPACE_ABS" | tr -cd 'A-Za-z0-9._-')"
  if [ -n "$REPO_NAME" ]; then
    CMDLINE="${CMDLINE} opencode.repo=${REPO_NAME}"
  fi
fi

ENV_EXPORTS=()
if [ "$NO_ENV" = "0" ]; then
  AUTO_ENV_KEYS=(
    ANTHROPIC_API_KEY
    OPENAI_API_KEY
    OPENROUTER_API_KEY
    GEMINI_API_KEY
    GOOGLE_GENERATIVE_AI_API_KEY
    GROQ_API_KEY
    XAI_API_KEY
    DEEPSEEK_API_KEY
    MISTRAL_API_KEY
    OPENCODE_API_KEY
    GITHUB_TOKEN
    GH_TOKEN
  )
  for key in "${AUTO_ENV_KEYS[@]}"; do
    if [ -n "${!key:-}" ]; then
      ENV_EXPORTS+=("export ${key}=$(quote_sh_single "${!key}")")
    fi
  done
fi

for spec in ${CLI_ENV_SPECS[@]+"${CLI_ENV_SPECS[@]}"}; do
  case "$spec" in
    *=*)
      key="${spec%%=*}"
      val="${spec#*=}"
      validate_env_key "$key"
      ENV_EXPORTS+=("export ${key}=$(quote_sh_single "$val")")
      ;;
    *)
      key="$spec"
      validate_env_key "$key"
      if [ -n "${!key+x}" ]; then
        ENV_EXPORTS+=("export ${key}=$(quote_sh_single "${!key}")")
      fi
      ;;
  esac
done

ENV_DIR=""
RESIZE_DIR=""
RESIZE_SOCK=""
RESIZE_PID=""
cleanup() {
  if [ -n "${RESIZE_PID:-}" ]; then
    kill "$RESIZE_PID" 2>/dev/null || true
    wait "$RESIZE_PID" 2>/dev/null || true
    RESIZE_PID=""
  fi
  if [ -n "${RESIZE_DIR:-}" ] && [ -d "$RESIZE_DIR" ]; then
    rm -rf "$RESIZE_DIR"
  fi
  if [ -n "${ENV_DIR:-}" ] && [ -d "$ENV_DIR" ]; then
    rm -rf "$ENV_DIR"
  fi
}

if [ "${#ENV_EXPORTS[@]}" -gt 0 ] || [ "${#OPENCODE_ARGS[@]}" -gt 0 ]; then
  trap cleanup EXIT INT TERM
  ENV_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opencode-os-env.XXXXXX")"
  chmod 700 "$ENV_DIR"
  if [ "${#ENV_EXPORTS[@]}" -gt 0 ]; then
    (
      umask 077
      printf '%s\n' "${ENV_EXPORTS[@]}" > "$ENV_DIR/env.sh"
    )
    chmod 600 "$ENV_DIR/env.sh"
  fi
  if [ "${#OPENCODE_ARGS[@]}" -gt 0 ]; then
    _quoted_args=""
    for _arg in "${OPENCODE_ARGS[@]}"; do
      _quoted_args="${_quoted_args} $(quote_sh_single "$_arg")"
    done
    (
      umask 077
      printf 'set --%s\n' "$_quoted_args" > "$ENV_DIR/args.sh"
    )
    chmod 600 "$ENV_DIR/args.sh"
  fi
  ENV_OPT_PATH="${ENV_DIR//,/,,}"
  VIRTFS_ARGS+=(-virtfs "local,path=${ENV_OPT_PATH},mount_tag=env,security_model=none,readonly=on")
  CMDLINE="${CMDLINE} opencode.env=1"
fi

RESIZE_ARGS=()
if [ -t 0 ]; then
  trap cleanup EXIT INT TERM
  RESIZE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opencode-os-resize.XXXXXX")"
  chmod 700 "$RESIZE_DIR"
  RESIZE_SOCK="$RESIZE_DIR/resize.sock"
  RESIZE_SOCK_OPT="${RESIZE_SOCK//,/,,}"
  RESIZE_ARGS=(
    -device virtio-serial-pci
    -chardev "socket,id=resize,path=${RESIZE_SOCK_OPT},server=on,wait=off"
    -device virtserialport,chardev=resize,name=opencode.resize
  )
fi

NIC_ARG="user,model=virtio-net-pci"
for fwd in ${PORT_FWDS[@]+"${PORT_FWDS[@]}"}; do
  NIC_ARG="${NIC_ARG},${fwd}"
done

QEMU_CMD=(
  qemu-system-aarch64
  -M virt
  -accel hvf
  -cpu host
  -m "$MEM"
  -smp "$CPUS"
  -kernel "$OUT/vmlinuz"
  -initrd "$OUT/initramfs"
  -append "$CMDLINE"
  -drive "file=$OUT/rootfs.sqsh,format=raw,if=virtio,readonly=on"
  ${STATE_ARGS[@]+"${STATE_ARGS[@]}"}
  ${VIRTFS_ARGS[@]+"${VIRTFS_ARGS[@]}"}
  ${RESIZE_ARGS[@]+"${RESIZE_ARGS[@]}"}
  -nic "$NIC_ARG"
  -nographic
)

if [ -n "$ENV_DIR" ] || [ -n "$RESIZE_DIR" ]; then
  if [ -n "$RESIZE_SOCK" ]; then
    python3 "$ROOT/scripts/resize-watch.py" "$RESIZE_SOCK" >/dev/null 2>&1 &
    RESIZE_PID=$!
  fi
  set +e
  "${QEMU_CMD[@]}"
  RC=$?
  set -e
  exit "$RC"
else
  exec "${QEMU_CMD[@]}"
fi
