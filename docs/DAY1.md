# Day 1 — OpenCode v2.7.0 running in Alpine inside QEMU (Dec 29, 2026)

**Result:** stock Alpine 3.25.1 aarch64 boots under QEMU 11.2 on Apple Silicon (UEFI), root logs in on the serial console, and OpenCode v2.7.0's TUI launches. The TUI stayed up for 25s (alt-screen on, terminal title `OpenCode`) and exited cleanly on Ctrl+C.

Not done yet: it's still the read-only live ISO + manual/scripted install (network + `apk add` + fetch binary). Next step is baking this into a persistent disk image with auto-login.

## What's needed on the host

- macOS 15+ on Apple Silicon
- `brew install qemu` (11.2.0; pulls ~29 deps, 666 MB installed)
- Alpine 3.25.1 `alpine-virt` aarch64 ISO (102 MB) — `alpine-virt-3.25.1-aarch64.iso`
- OpenCode v2.7.0 **musl arm64** tarball — `opencode-linux-arm64-musl.tar.gz` (122 MB) from the GitHub release
- A writable copy of `edk2-aarch64-vars.fd` (64 MB) for UEFI variables

## QEMU command

```sh
qemu-system-aarch64 -M virt -cpu max -m 4096 -smp 2 \
  -drive if=pflash,format=raw,readonly=on,file=/opt/homebrew/share/qemu/edk2-aarch64-code.fd \
  -drive if=pflash,format=raw,file=build/efi-vars.fd \
  -drive file=build/alpine-virt-3.25.1-aarch64.iso,format=raw,if=virtio,media=cdrom,readonly=on \
  -nic user,model=virtio-net-pci \
  -nographic
```

Boot goes through UEFI (edk2) → Alpine 3.25.1 on kernel `7.3.9-0-virt` aarch64 → `localhost login:` on `ttyAMA0`. Log in as `root` (no password).

## Inside the VM, to get OpenCode running

```sh
# 1. bring up networking (QEMU user-net, guest = 10.0.2.15, host = 10.0.2.2, DNS = 10.0.2.3)
ip link set lo up
ip link set eth0 up
udhcpc -i eth0 -q -n
echo nameserver 10.0.2.3 > /etc/resolv.conf

# 2. the live ISO's only apk repo is /media/vda/apks (no libstdc++); add main
echo http://dl-cdn.alpinelinux.org/alpine/v3.25/main >> /etc/apk/repositories
apk add --no-cache libstdc++

# 3. get the arm64 musl build of OpenCode
#    (dev shortcut: host runs `python3 -m http.server 8765` in build/, VM fetches from 10.0.2.2)
wget -q http://10.0.2.2:8765/opencode-linux-arm64-musl.tar.gz -O /tmp/oc.tgz
tar -xzf /tmp/oc.tgz -C /usr/local/bin
chmod +x /usr/local/bin/opencode

opencode --version   # -> opencode v2.7.0

# 4. launch the TUI on the serial console
export TERM=xterm-256color HOME=/root
stty rows 40 cols 120
opencode --standalone
```

## Gotchas found

- **`opencode` needs `libstdc++.so.6`** (the musl tarball is still linked against C++ stdlib). Without it: `Error loading shared library libstdc++.so.6`. Installing `libstdc++` via apk fixes it.
- **Alpine live ISO has no remote apk repo** — only `/media/vda/apks`. `apk add libstdc++` says `no such package` until you append the 3.25/main repo URL.
- **Loopback is down by default.** `ip link set lo up` is mandatory, otherwise `opencode serve` dies with `EADDRNOTAVAIL: address not available, listen`.
- **Use `opencode --standalone`** on the live ISO — the default path tries to spawn/connect a background service; `--standalone` runs a private server directly.
- **Serial console needs a size.** `stty rows 40 cols 120` + `TERM=xterm-256color` makes the TUI lay out reasonably. Without a pty size the TUI still launches, just cramped/unreadable in the log.
- The QEMU console is attached to the terminal with `-nographic`; `Ctrl-A X` kills QEMU if needed.

## Artifacts from the spike (local, gitignored under `build/`)

- `alpine-virt-3.25.1-aarch64.iso` (+ sha256 verified)
- `opencode-linux-arm64-musl.tar.gz` and extracted `opencode` ELF (aarch64, musl interpreter)
- `boot1.log` — first Alpine boot + uname + clean poweroff
- `boot4-opencode.log` — `opencode --version` + `--help` inside the VM
- `boot8-tui.log` — TUI launch (alt-screen/OSC sequences, title `OpenCode`) + Ctrl+C exit
- `*.exp` — expect scripts driving login → network → install → run over the serial console

## Next

1. Turn the expect flow into `scripts/dev-run.sh` (QEMU + host HTTP server) so one command gets to the TUI.
2. Build a real disk image (Alpine installed to disk, OpenCode + libstdc++ included) with `agent` user, auto-login, `exec opencode`.
3. Split state onto a second disk, add `make run` / `make reset`.
4. Boot splash + size/boot-time numbers.
