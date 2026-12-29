#!/bin/sh
# Runs inside the temporary Alpine builder VM to construct the immutable OpenCode OS
# image (vmlinuz + initramfs + squashfs rootfs) and upload artifacts to the host.
set -eu

HOST_URL="$1"
TGZ_NAME="$2"
ALPINE_REPO="http://dl-cdn.alpinelinux.org/alpine/v3.25/main"
ALPINE_COMMUNITY_REPO="http://dl-cdn.alpinelinux.org/alpine/v3.25/community"
ROOTFS="/tmp/rootfs"

echo "[builder] installing host-side build utilities (squashfs-tools, curl)..."
echo "$ALPINE_REPO" >> /etc/apk/repositories
apk add --no-cache squashfs-tools curl >/tmp/apk-host.log 2>&1

echo "[builder] bootstrapping minimal Alpine 3.25 aarch64 rootfs..."
mkdir -p "$ROOTFS/etc/apk"
cp -a /etc/apk/keys "$ROOTFS/etc/apk/keys"
printf '%s\n%s\n' "$ALPINE_REPO" "$ALPINE_COMMUNITY_REPO" > "$ROOTFS/etc/apk/repositories"

apk --root "$ROOTFS" --initdb --arch aarch64 --no-cache add \
  alpine-baselayout \
  alpine-keys \
  busybox \
  busybox-binsh \
  musl \
  libstdc++ \
  ca-certificates-bundle \
  e2fsprogs \
  ncurses-terminfo-base \
  bash \
  git \
  ripgrep \
  fd \
  jq \
  curl \
  openssh-client \
  python3 \
  mkinitfs \
  linux-virt \
  >/tmp/apk-rootfs.log 2>&1

echo "[builder] rebuilding minimal initramfs (base + virtio + squashfs)..."
KVER="$(ls "$ROOTFS/lib/modules" | head -n 1)"
cat > "$ROOTFS/etc/mkinitfs/mkinitfs.conf" << 'EOF'
features="base virtio squashfs"
EOF
chroot "$ROOTFS" /sbin/mkinitfs -c /etc/mkinitfs/mkinitfs.conf -o /boot/initramfs-virt "$KVER" >/tmp/mkinitfs.log 2>&1
cp "$ROOTFS/boot/vmlinuz-virt" /tmp/vmlinuz
cp "$ROOTFS/boot/initramfs-virt" /tmp/initramfs
test -x "$ROOTFS/sbin/mkfs.ext4" -o -x "$ROOTFS/usr/sbin/mkfs.ext4" || { echo "[builder] ERROR: mkfs.ext4 missing"; exit 1; }

echo "[builder] installing OpenCode binary..."
mkdir -p "$ROOTFS/usr/local/bin"
curl -fsS "${HOST_URL}/assets/${TGZ_NAME}" -o /tmp/oc.tgz
tar -xzf /tmp/oc.tgz -C "$ROOTFS/usr/local/bin"
rm -f /tmp/oc.tgz
chmod 755 "$ROOTFS/usr/local/bin/opencode"

echo "[builder] configuring users, networking, and PID 1 init..."
mkdir -p "$ROOTFS/sbin" "$ROOTFS/home/agent" "$ROOTFS/workspace" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev" "$ROOTFS/tmp" "$ROOTFS/run"

curl -fsS "${HOST_URL}/guest/opencode-init" -o "$ROOTFS/sbin/opencode-init"
chmod 755 "$ROOTFS/sbin/opencode-init"

# Non-root agent user (uid 1000, gid 1000)
if ! grep -q '^agent:' "$ROOTFS/etc/group"; then
  echo 'agent:x:1000:' >> "$ROOTFS/etc/group"
fi
if ! grep -q '^agent:' "$ROOTFS/etc/passwd"; then
  echo 'agent:x:1000:1000:OpenCode Agent:/home/agent:/bin/bash' >> "$ROOTFS/etc/passwd"
fi
if ! grep -q '^agent:' "$ROOTFS/etc/shadow"; then
  echo 'agent:!:19700:0:99999:7:::' >> "$ROOTFS/etc/shadow"
fi
chown 1000:1000 "$ROOTFS/home/agent" "$ROOTFS/workspace"

cat > "$ROOTFS/etc/gitconfig" << 'EOF'
[safe]
	directory = *
EOF

printf 'opencode-os\n' > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" << 'EOF'
127.0.0.1   localhost opencode-os
::1         localhost opencode-os
EOF
printf 'nameserver 10.0.2.3\n' > "$ROOTFS/etc/resolv.conf"

# Strip kernel/boot files and caches from rootfs (kernel + initramfs are booted directly)
rm -rf "$ROOTFS/boot"/* "$ROOTFS/var/cache/apk"/* "$ROOTFS/usr/share/doc" "$ROOTFS/usr/share/man"

echo "[builder] packing immutable squashfs rootfs (zstd)..."
mksquashfs "$ROOTFS" /tmp/rootfs.sqsh \
  -comp zstd -Xcompression-level 3 \
  -noappend -no-progress \
  -processors "$(nproc)" \
  >/tmp/mksquashfs.log 2>&1

ls -lh /tmp/vmlinuz /tmp/initramfs /tmp/rootfs.sqsh

echo "[builder] uploading build artifacts to host..."
curl -fsS -H "Expect:" --upload-file /tmp/vmlinuz "${HOST_URL}/out/vmlinuz"
curl -fsS -H "Expect:" --upload-file /tmp/initramfs "${HOST_URL}/out/initramfs"
curl -fsS -H "Expect:" --upload-file /tmp/rootfs.sqsh "${HOST_URL}/out/rootfs.sqsh"

echo "[builder] done"
printf 'BUILD_%s\n' OK
