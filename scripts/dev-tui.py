#!/usr/bin/env python3
"""Boot Alpine live ISO in QEMU (HVF), install OpenCode in RAM, and proxy the TUI.

Replaces macOS /usr/bin/expect (Expect 5.45), which drops the PTY master and sends
SIGHUP to QEMU mid-render under fast HVF UTF-8/ANSI bursts.
"""

from __future__ import annotations

import errno
import fcntl
import functools
import http.server
import os
import pty
import select
import shutil
import signal
import socketserver
import struct
import subprocess
import sys
import termios
import threading
import time
import tty
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
BUILD_DIR = ROOT / "build"
ISO_PATH = BUILD_DIR / "alpine-virt-3.25.1-aarch64.iso"
VARS_PATH = BUILD_DIR / "efi-vars.fd"
TGZ_NAME = "opencode-linux-arm64-musl.tar.gz"
QEMU_SHARE = Path(os.environ.get("QEMU_SHARE", "/opt/homebrew/share/qemu"))
FW_PATH = QEMU_SHARE / "edk2-aarch64-code.fd"
VERBOSE = os.environ.get("VERBOSE", "0") not in ("", "0", "false", "False")


def log(msg: str) -> None:
    sys.stderr.write(f"[opencode-os] {msg}\n")
    sys.stderr.flush()


def write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    written = 0
    while written < len(view):
        try:
            n = os.write(fd, view[written:])
            if n <= 0:
                return
            written += n
        except InterruptedError:
            continue
        except OSError as exc:
            if exc.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                select.select([], [fd], [], 0.05)
                continue
            return


def get_term_size() -> tuple[int, int]:
    """Return (rows, cols) from controlling tty, env, or sane fallback."""
    for fd in (0, 1, 2):
        if os.isatty(fd):
            try:
                packed = fcntl.ioctl(fd, termios.TIOCGWINSZ, b"\x00" * 8)
                rows, cols, _, _ = struct.unpack("HHHH", packed)
                if rows > 0 and cols > 0:
                    return rows, cols
            except OSError:
                pass
    try:
        rows = int(os.environ.get("ROWS", "0"))
        cols = int(os.environ.get("COLS", "0"))
        if rows > 0 and cols > 0:
            return rows, cols
    except ValueError:
        pass
    sz = shutil.get_terminal_size(fallback=(120, 40))
    return (sz.lines if sz.lines > 0 else 40, sz.columns if sz.columns > 0 else 120)


def set_pty_size(fd: int, rows: int, cols: int) -> None:
    try:
        fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    except OSError:
        pass


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        if VERBOSE:
            sys.stderr.write(f"[http] {format % args}\n")


class ReusableTCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def start_asset_server(directory: Path) -> tuple[ReusableTCPServer, int]:
    handler = functools.partial(QuietHandler, directory=str(directory))
    server = ReusableTCPServer(("127.0.0.1", 0), handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server, port


class BootSession:
    def __init__(self, master_fd: int, proc: subprocess.Popen[bytes]) -> None:
        self.master_fd = master_fd
        self.proc = proc
        self.buf = bytearray()
        self.history = bytearray()

    def send(self, text: str) -> None:
        write_all(self.master_fd, text.encode("utf-8"))

    def expect(self, marker: bytes, timeout: float = 120.0, stage: str = "") -> bytes:
        _, matched = self.expect_any((marker,), timeout=timeout, stage=stage)
        return matched

    def expect_any(
        self, markers: tuple[bytes, ...], timeout: float = 120.0, stage: str = ""
    ) -> tuple[bytes, bytes]:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            remaining = max(0.05, min(0.25, deadline - time.monotonic()))
            try:
                readable, _, _ = select.select([self.master_fd], [], [], remaining)
            except InterruptedError:
                continue
            if readable:
                try:
                    chunk = os.read(self.master_fd, 65536)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        chunk = b""
                    else:
                        raise
                if not chunk:
                    raise RuntimeError(
                        f"QEMU exited unexpectedly during {stage or 'boot'} (rc={self.proc.poll()})"
                    )
                if VERBOSE:
                    write_all(2, chunk)
                self.buf.extend(chunk)
                self.history.extend(chunk)
                if len(self.history) > 32768:
                    del self.history[:-32768]
                best_idx = -1
                best_marker = b""
                for marker in markers:
                    idx = self.buf.find(marker)
                    if idx != -1 and (best_idx == -1 or idx < best_idx):
                        best_idx = idx
                        best_marker = marker
                if best_idx != -1:
                    end = best_idx + len(best_marker)
                    matched = bytes(self.buf[:end])
                    del self.buf[:end]
                    return best_marker, matched
            if self.proc.poll() is not None:
                raise RuntimeError(
                    f"QEMU exited early during {stage or 'boot'} (rc={self.proc.returncode})"
                )
        raise TimeoutError(f"Timed out waiting for {stage or markers!r}")

    def drain_initial(self) -> bytes:
        data = bytes(self.buf)
        self.buf.clear()
        return data


def main() -> int:
    if not FW_PATH.is_file():
        log(f"Missing UEFI firmware: {FW_PATH}")
        return 1
    if not ISO_PATH.is_file():
        log(f"Missing Alpine ISO: {ISO_PATH}")
        return 1
    if not (BUILD_DIR / TGZ_NAME).is_file():
        log(f"Missing OpenCode tarball: {BUILD_DIR / TGZ_NAME}")
        return 1

    server, http_port = start_asset_server(BUILD_DIR)
    rows, cols = get_term_size()
    master_fd, slave_fd = pty.openpty()
    tty.setraw(slave_fd)
    set_pty_size(slave_fd, rows, cols)

    qemu_cmd = [
        "qemu-system-aarch64",
        "-M", "virt",
        "-accel", "hvf",
        "-cpu", "host",
        "-m", "4096",
        "-smp", "2",
        "-drive", f"if=pflash,format=raw,readonly=on,file={FW_PATH}",
        "-drive", f"if=pflash,format=raw,file={VARS_PATH}",
        "-drive", f"file={ISO_PATH},format=raw,if=virtio,media=cdrom,readonly=on",
        "-nic", "user,model=virtio-net-pci",
        "-nographic",
    ]

    t0 = time.monotonic()
    log("Booting Alpine Linux in QEMU (HVF)...")
    proc = subprocess.Popen(
        qemu_cmd,
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        close_fds=True,
        start_new_session=True,
    )
    os.close(slave_fd)

    session = BootSession(master_fd, proc)
    stdin_fd = sys.stdin.fileno()
    stdout_fd = sys.stdout.fileno()
    stdin_is_tty = os.isatty(stdin_fd)
    old_termios = None

    try:
        session.expect(b"login:", timeout=120, stage="Alpine login prompt")
        session.send("root\n")
        session.expect(b"~#", timeout=30, stage="root shell")

        log(f"Alpine booted in {time.monotonic() - t0:.1f}s; setting up network & libstdc++...")
        net_apk_cmd = (
            "ip link set lo up && "
            "ip link set eth0 up && "
            "udhcpc -i eth0 -q -n >/tmp/net.log 2>&1 && "
            "echo nameserver 10.0.2.3 > /etc/resolv.conf && "
            "echo http://dl-cdn.alpinelinux.org/alpine/v3.25/main >> /etc/apk/repositories && "
            "apk add --no-cache libstdc++ >/tmp/apk.log 2>&1 && "
            "printf 'APK_%s\\n' OK || "
            "{ cat /tmp/net.log /tmp/apk.log 2>/dev/null; printf 'APK_%s\\n' FAIL; }\n"
        )
        session.send(net_apk_cmd)
        marker, out = session.expect_any((b"APK_OK", b"APK_FAIL"), timeout=120, stage="network/apk")
        if marker != b"APK_OK":
            log("Failed to configure network or install libstdc++:")
            sys.stderr.write(out.decode("utf-8", errors="replace"))
            return 1
        session.expect(b"~#", timeout=10, stage="shell after apk")

        log(f"Installing OpenCode ({TGZ_NAME})...")
        fetch_cmd = (
            f"wget -q http://10.0.2.2:{http_port}/{TGZ_NAME} -O /tmp/oc.tgz && "
            "tar -xzf /tmp/oc.tgz -C /usr/local/bin && "
            "rm -f /tmp/oc.tgz && "
            "chmod +x /usr/local/bin/opencode && "
            "printf 'FETCH_%s\\n' OK || "
            "printf 'FETCH_%s\\n' FAIL\n"
        )
        session.send(fetch_cmd)
        marker, out = session.expect_any(
            (b"FETCH_OK", b"FETCH_FAIL"), timeout=120, stage="opencode fetch"
        )
        if marker != b"FETCH_OK":
            log("Failed to fetch or extract OpenCode inside VM:")
            sys.stderr.write(out.decode("utf-8", errors="replace"))
            return 1
        session.expect(b"~#", timeout=10, stage="shell after fetch")

        log(f"Ready in {time.monotonic() - t0:.1f}s — launching OpenCode (Ctrl+C twice to quit)...")

        # Re-read terminal size right before launching TUI in case window resized during boot
        rows, cols = get_term_size()
        set_pty_size(master_fd, rows, cols)

        def on_winch(_signum: int, _frame: object) -> None:
            r, c = get_term_size()
            set_pty_size(master_fd, r, c)

        signal.signal(signal.SIGWINCH, on_winch)

        launch_cmd = (
            f"export TERM=xterm-256color COLORTERM=truecolor HOME=/root; "
            f"stty rows {rows} cols {cols} 2>/dev/null; "
            f"printf 'OC_%s\\n' GO; "
            f"/usr/local/bin/opencode --standalone; "
            f"rc=$?; "
            f"if [ \"$rc\" -ne 0 ] && [ \"$rc\" -ne 130 ]; then "
            f"printf '\\n[opencode-os] opencode exited with code %s — dropping to shell (type poweroff -f to exit)\\n' \"$rc\"; "
            f"exec /bin/sh; "
            f"fi; "
            f"poweroff -f\n"
        )
        session.send(launch_cmd)
        session.expect(b"OC_GO", timeout=15, stage="opencode launch")
        session.expect(b"\n", timeout=5, stage="opencode launch newline")

        if stdin_is_tty:
            old_termios = termios.tcgetattr(stdin_fd)
            tty.setraw(stdin_fd)

        leftover = session.drain_initial()
        if leftover:
            write_all(stdout_fd, leftover)

        watch_stdin = True
        while True:
            rlist = [master_fd]
            if watch_stdin:
                rlist.append(stdin_fd)
            try:
                readable, _, _ = select.select(rlist, [], [], 0.25)
            except InterruptedError:
                continue

            if master_fd in readable:
                try:
                    data = os.read(master_fd, 65536)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not data:
                    break
                write_all(stdout_fd, data)

            if watch_stdin and stdin_fd in readable:
                try:
                    data = os.read(stdin_fd, 4096)
                except OSError:
                    watch_stdin = False
                    data = b""
                if not data:
                    watch_stdin = False
                else:
                    write_all(master_fd, data)

            if proc.poll() is not None:
                # Drain any final bytes from PTY before exiting
                while True:
                    r, _, _ = select.select([master_fd], [], [], 0.05)
                    if not r:
                        break
                    try:
                        tail = os.read(master_fd, 65536)
                    except OSError:
                        break
                    if not tail:
                        break
                    write_all(stdout_fd, tail)
                break

        return proc.wait(timeout=10)

    except (TimeoutError, RuntimeError) as exc:
        log(f"ERROR: {exc}")
        if not VERBOSE and session.history:
            tail_text = session.history[-4000:].decode("utf-8", errors="replace")
            sys.stderr.write("\n--- last VM console output ---\n" + tail_text + "\n")
        return 1
    except KeyboardInterrupt:
        return 130
    finally:
        if old_termios is not None:
            try:
                termios.tcsetattr(stdin_fd, termios.TCSAFLUSH, old_termios)
            except OSError:
                pass
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        try:
            os.close(master_fd)
        except OSError:
            pass
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    sys.exit(main())
