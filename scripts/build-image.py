#!/usr/bin/env python3
"""Build the OpenCode OS immutable image (vmlinuz + initramfs + rootfs.sqsh).

Runs completely unattended on macOS Apple Silicon using QEMU (HVF) and an Alpine
live ISO as the ephemeral builder — no Docker and no sudo required.
"""

from __future__ import annotations

import errno
import http.server
import os
import pty
import select
import shutil
import socketserver
import subprocess
import sys
import threading
import time
import tty
import urllib.request
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
BUILD_DIR = ROOT / "build"
OUT_DIR = BUILD_DIR / "out"
BOOT_CACHE = BUILD_DIR / ".boot-cache"
GUEST_DIR = ROOT / "scripts" / "guest"

ALPINE_VERSION = "3.25.1"
ISO_NAME = f"alpine-virt-{ALPINE_VERSION}-aarch64.iso"
ISO_URL = f"https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/aarch64/{ISO_NAME}"

OPENCODE_VERSION = "v2.7.0"
TGZ_NAME = "opencode-linux-arm64-musl.tar.gz"
TGZ_URL = f"https://github.com/anomalyco/opencode/releases/download/{OPENCODE_VERSION}/{TGZ_NAME}"

ARTIFACTS = ("vmlinuz", "initramfs", "rootfs.sqsh")
VERBOSE = os.environ.get("VERBOSE", "0") not in ("", "0", "false", "False")


def log(msg: str) -> None:
    sys.stderr.write(f"[build] {msg}\n")
    sys.stderr.flush()


def ensure_file(path: Path, url: str, label: str) -> None:
    if path.is_file():
        return
    log(f"Downloading {label}...")
    tmp = path.with_suffix(path.suffix + ".part")
    subprocess.run(["curl", "-fL", "--progress-bar", "-o", str(tmp), url], check=True)
    tmp.replace(path)


def extract_iso_boot_files(iso_path: Path) -> tuple[Path, Path]:
    BOOT_CACHE.mkdir(parents=True, exist_ok=True)
    kernel = BOOT_CACHE / "vmlinuz-virt"
    initrd = BOOT_CACHE / "initramfs-virt"
    if not (kernel.is_file() and initrd.is_file()):
        log("Extracting builder kernel & initramfs from Alpine ISO...")
        subprocess.run(
            [
                "bsdtar",
                "-xf",
                str(iso_path),
                "-C",
                str(BOOT_CACHE),
                "--strip-components=1",
                "boot/vmlinuz-virt",
                "boot/initramfs-virt",
            ],
            check=True,
        )
    return kernel, initrd


def make_handler(out_tmp_dir: Path, received: set[str]):
    class BuildServerHandler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: object) -> None:
            if VERBOSE:
                sys.stderr.write(f"[build-http] {fmt % args}\n")

        def do_GET(self) -> None:
            if self.path.startswith("/assets/"):
                name = Path(self.path[len("/assets/"):]).name
                target = BUILD_DIR / name
            elif self.path.startswith("/guest/"):
                name = Path(self.path[len("/guest/"):]).name
                target = GUEST_DIR / name
            else:
                self.send_error(404)
                return

            if not target.is_file():
                self.send_error(404)
                return

            self.send_response(200)
            self.send_header("Content-Length", str(target.stat().st_size))
            self.end_headers()
            with target.open("rb") as fh:
                shutil.copyfileobj(fh, self.wfile, length=1024 * 1024)

        def do_PUT(self) -> None:
            if not self.path.startswith("/out/"):
                self.send_error(404)
                return
            name = Path(self.path[len("/out/"):]).name
            if name not in ARTIFACTS:
                self.send_error(403)
                return
            length = int(self.headers.get("Content-Length", "0"))
            dest = out_tmp_dir / name
            remaining = length
            with dest.open("wb") as fh:
                while remaining > 0:
                    chunk = self.rfile.read(min(1024 * 1024, remaining))
                    if not chunk:
                        break
                    fh.write(chunk)
                    remaining -= len(chunk)
            if remaining != 0:
                self.send_error(400, "incomplete upload")
                return
            received.add(name)
            self.send_response(200)
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"OK")

    return BuildServerHandler


class ReusableTCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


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


class BuilderVM:
    def __init__(self, master_fd: int, proc: subprocess.Popen[bytes]) -> None:
        self.master_fd = master_fd
        self.proc = proc
        self.buf = bytearray()
        self.history = bytearray()
        self.line_buf = bytearray()

    def send(self, text: str) -> None:
        write_all(self.master_fd, text.encode("utf-8"))

    def expect_any(
        self, markers: tuple[bytes, ...], timeout: float = 300.0, stage: str = ""
    ) -> tuple[bytes, bytes]:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            remaining = max(0.05, min(0.25, deadline - time.monotonic()))
            r, _, _ = select.select([self.master_fd], [], [], remaining)
            if r:
                try:
                    chunk = os.read(self.master_fd, 65536)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        chunk = b""
                    else:
                        raise
                if not chunk:
                    raise RuntimeError(f"Builder VM exited unexpectedly during {stage}")
                self.buf.extend(chunk)
                self.history.extend(chunk)
                if len(self.history) > 65536:
                    del self.history[:-65536]
                if VERBOSE:
                    write_all(2, chunk)
                else:
                    self.line_buf.extend(chunk)
                    while b"\n" in self.line_buf:
                        nl = self.line_buf.index(b"\n")
                        line = bytes(self.line_buf[:nl]).strip()
                        del self.line_buf[: nl + 1]
                        if line.startswith(b"[builder]"):
                            sys.stderr.write(line.decode("utf-8", errors="replace") + "\n")
                            sys.stderr.flush()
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
                raise RuntimeError(f"Builder VM exited early during {stage} (rc={self.proc.returncode})")
        raise TimeoutError(f"Timed out waiting for {stage}")


def fmt_mb(n_bytes: int) -> str:
    return f"{n_bytes / (1024 * 1024):.1f} MB"


def main() -> int:
    if not shutil.which("qemu-system-aarch64"):
        log("Missing qemu-system-aarch64 (install with: brew install qemu)")
        return 1

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    out_tmp_dir = BUILD_DIR / ".out-tmp"
    if out_tmp_dir.exists():
        shutil.rmtree(out_tmp_dir)
    out_tmp_dir.mkdir(parents=True)

    iso_path = BUILD_DIR / ISO_NAME
    tgz_path = BUILD_DIR / TGZ_NAME
    ensure_file(iso_path, ISO_URL, f"Alpine {ALPINE_VERSION} virt ISO")
    ensure_file(tgz_path, TGZ_URL, f"OpenCode {OPENCODE_VERSION} arm64 musl tarball")
    builder_kernel, builder_initrd = extract_iso_boot_files(iso_path)

    received: set[str] = set()
    server = ReusableTCPServer(("127.0.0.1", 0), make_handler(out_tmp_dir, received))
    http_port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    master_fd, slave_fd = pty.openpty()
    tty.setraw(slave_fd)

    cpus = str(min(4, os.cpu_count() or 2))
    qemu_cmd = [
        "qemu-system-aarch64",
        "-M", "virt",
        "-accel", "hvf",
        "-cpu", "host",
        "-m", "3072",
        "-smp", cpus,
        "-kernel", str(builder_kernel),
        "-initrd", str(builder_initrd),
        "-append", "modules=loop,squashfs,virtio_blk quiet console=ttyAMA0",
        "-drive", f"file={iso_path},format=raw,if=virtio,media=cdrom,readonly=on",
        "-nic", "user,model=virtio-net-pci",
        "-nographic",
    ]

    t0 = time.monotonic()
    log(f"Booting ephemeral Alpine builder VM ({cpus} vCPUs, HVF direct kernel boot)...")
    proc = subprocess.Popen(
        qemu_cmd,
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        close_fds=True,
        start_new_session=True,
    )
    os.close(slave_fd)

    vm = BuilderVM(master_fd, proc)
    try:
        vm.expect_any((b"login:",), timeout=90, stage="builder login")
        vm.send("root\n")
        vm.expect_any((b"~#",), timeout=30, stage="builder shell")
        log(f"Builder VM ready in {time.monotonic() - t0:.1f}s")

        host_url = f"http://10.0.2.2:{http_port}"
        run_cmd = (
            "ip link set lo up && "
            "ip link set eth0 up && "
            "ip addr add 10.0.2.15/24 dev eth0 && "
            "ip route add default via 10.0.2.2 && "
            "echo nameserver 10.0.2.3 > /etc/resolv.conf && "
            f"wget -q {host_url}/guest/build-rootfs.sh -O /tmp/build-rootfs.sh && "
            f"sh /tmp/build-rootfs.sh {host_url} {TGZ_NAME} || "
            "{ echo '--- BUILD FAILED ---'; cat /tmp/apk-host.log /tmp/apk-rootfs.log /tmp/mkinitfs.log /tmp/mksquashfs.log 2>/dev/null; printf 'BUILD_%s\\n' FAIL; }\n"
        )
        vm.send(run_cmd)
        marker, _ = vm.expect_any((b"BUILD_OK", b"BUILD_FAIL"), timeout=300, stage="rootfs build")
        if marker != b"BUILD_OK":
            raise RuntimeError("Guest build script failed (see output above)")

        vm.send("poweroff -f\n")
        proc.wait(timeout=15)

        missing = [a for a in ARTIFACTS if a not in received]
        if missing:
            raise RuntimeError(f"Missing uploaded artifacts: {missing}")

        total_size = 0
        for name in ARTIFACTS:
            src = out_tmp_dir / name
            dst = OUT_DIR / name
            src.replace(dst)
            total_size += dst.stat().st_size

        elapsed = time.monotonic() - t0
        log(
            f"Built image in {elapsed:.1f}s -> {OUT_DIR.relative_to(ROOT)}/ "
            f"(vmlinuz {fmt_mb((OUT_DIR / 'vmlinuz').stat().st_size)}, "
            f"initramfs {fmt_mb((OUT_DIR / 'initramfs').stat().st_size)}, "
            f"rootfs.sqsh {fmt_mb((OUT_DIR / 'rootfs.sqsh').stat().st_size)}, "
            f"total {fmt_mb(total_size)})"
        )
        return 0

    except (TimeoutError, RuntimeError) as exc:
        log(f"ERROR: {exc}")
        if not VERBOSE and vm.history:
            sys.stderr.write("\n--- builder console tail ---\n")
            sys.stderr.write(vm.history[-6000:].decode("utf-8", errors="replace") + "\n")
        return 1
    finally:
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
        if out_tmp_dir.exists():
            shutil.rmtree(out_tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
