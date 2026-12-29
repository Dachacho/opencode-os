#!/usr/bin/env python3
"""Forward live host terminal resizes to QEMU's virtio-serial UNIX socket."""

from __future__ import annotations

import fcntl
import os
import select
import signal
import socket
import struct
import sys
import termios
import time


def get_winsz(tty_fd: int) -> tuple[int, int]:
    """Return (rows, cols) for tty_fd via TIOCGWINSZ."""
    buf = fcntl.ioctl(tty_fd, termios.TIOCGWINSZ, b"\x00" * 8)
    rows, cols, _, _ = struct.unpack("HHHH", buf)
    return rows, cols


def connect_socket(
    sock_path: str, timeout: float = 5.0, should_stop=None
) -> socket.socket | None:
    """Connect to the virtio-serial UNIX socket, retrying while QEMU starts."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if should_stop is not None and should_stop():
            return None
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.connect(sock_path)
            return sock
        except OSError:
            sock.close()
            time.sleep(0.05)
    return None


def main() -> int:
    if len(sys.argv) != 2 or not sys.argv[1]:
        sys.stderr.write("usage: resize-watch.py <unix-socket-path>\n")
        return 2

    sock_path = sys.argv[1]

    try:
        tty_fd = os.open("/dev/tty", os.O_RDONLY | os.O_NONBLOCK)
    except OSError:
        return 0

    sock: socket.socket | None = None
    try:
        try:
            last = get_winsz(tty_fd)
        except OSError:
            return 0

        resized = False
        stopping = False

        def on_winch(_signum: int, _frame: object) -> None:
            nonlocal resized
            resized = True

        def on_stop(_signum: int, _frame: object) -> None:
            nonlocal stopping
            stopping = True

        signal.signal(signal.SIGWINCH, on_winch)
        signal.signal(signal.SIGTERM, on_stop)
        signal.signal(signal.SIGINT, on_stop)

        sock = connect_socket(
            sock_path, timeout=5.0, should_stop=lambda: stopping
        )
        if sock is None or stopping:
            return 0

        # Send immediately if the terminal was resized while QEMU started up.
        try:
            cur = get_winsz(tty_fd)
        except OSError:
            return 0
        if cur != last and cur[0] > 0 and cur[1] > 0:
            try:
                sock.sendall(f"{cur[0]} {cur[1]}\n".encode("ascii"))
            except OSError:
                return 0
            last = cur

        while not stopping:
            try:
                readable, _, _ = select.select([sock], [], [], 0.2)
            except InterruptedError:
                readable = []
            except OSError:
                return 0

            if readable:
                try:
                    data = sock.recv(1024)
                except OSError:
                    return 0
                if not data:
                    return 0

            if stopping:
                return 0

            # Always check winsz on wakeup as well as on SIGWINCH so resizes
            # are caught even when QEMU owns the foreground process group.
            resized = False
            try:
                cur = get_winsz(tty_fd)
            except OSError:
                return 0
            if cur != last and cur[0] > 0 and cur[1] > 0:
                try:
                    sock.sendall(f"{cur[0]} {cur[1]}\n".encode("ascii"))
                except OSError:
                    return 0
                last = cur
    finally:
        if sock is not None:
            try:
                sock.close()
            except OSError:
                pass
        try:
            os.close(tty_fd)
        except OSError:
            pass

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
