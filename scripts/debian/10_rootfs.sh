#!/usr/bin/env bash
# D1: build the TensorOS root filesystem on a Debian 13 base.
#
#   Debian trixie "minbase" + configs/debian/packages.txt (mmdebstrap, rootless)
#   + the AI engine: llama-stage (05_build_llama.sh) and NVIDIA's userspace
#     libraries + firmware from nvidia-stage (04_build_nvidia.sh; its kernel
#     modules are for the stage-1 kernel and are left out: D2 builds them for
#     Debian's kernel)
#   + TensorOS tools from rootfs_overlay/ and debian/overlay/ (systemd services)
#   -> $BUILD_DIR/debian/filesystem.squashfs   (the read-only OS, booted by live-boot)
#   -> $BUILD_DIR/debian/vmlinuz, initrd.img   (Debian's signed kernel, live-boot initramfs)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

OUT="$BUILD_DIR/debian"
STAGE="$OUT/stage"
TAR="$OUT/rootfs.tar"
PKG_FILE="$REPO_DIR/configs/debian/packages.txt"

for t in mmdebstrap sqfstar newuidmap; do
  command -v "$t" >/dev/null || die "$t not found. Install: sudo apt install -y mmdebstrap squashfs-tools uidmap"
done
[[ -d "$BUILD_DIR/llama-stage" ]] || die "Missing $BUILD_DIR/llama-stage; run scripts/05_build_llama.sh"
[[ -d "$BUILD_DIR/nvidia-stage" ]] || die "Missing $BUILD_DIR/nvidia-stage; run scripts/04_build_nvidia.sh"
NVMOD="$BUILD_DIR/debian/nvidia"
[[ -f "$NVMOD/kernel.release" ]] || die "Missing $NVMOD; run scripts/debian/05_nvidia.sh (the NVIDIA modules decide the kernel version)"
KREL=$(cat "$NVMOD/kernel.release")
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"
[[ -f "$SB_KEY.cer" ]] || die "Missing $SB_KEY.cer; run scripts/01a_secureboot.sh"
PUB_KEYRING=$(deb_keyring_public)
mkdir -p "$OUT"

# --- 1. Stage our files ---------------------------------------------------------------
log "Staging TensorOS files"
rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -a "$BUILD_DIR/llama-stage/." "$STAGE/"
# NVIDIA userspace (libcuda, nvidia-smi), firmware and license; not the modules.
(cd "$BUILD_DIR/nvidia-stage" && tar --exclude='./lib/modules' -cf - .) | tar -C "$STAGE" -xf -
# Libraries Debian provides itself must come from Debian (see 02_build_rootfs.sh).
for libdir in "$STAGE/usr/lib/x86_64-linux-gnu" "$STAGE/lib/x86_64-linux-gnu"; do
  [[ -d "$libdir" ]] || continue
  find "$libdir" -maxdepth 1 \( -type f -o -type l \) -name 'lib*.so*' \
    ! -name 'libcuda*' ! -name 'libnvidia-*' ! -name 'libcudart*' ! -name 'libcublas*' \
    ! -name 'libllama*' ! -name 'libggml*' ! -name 'libmtmd*' -delete
done
# Merged /usr: staged lib/, bin/ belong under usr/.
for d in lib lib64 bin sbin; do
  if [[ -d "$STAGE/$d" && ! -L "$STAGE/$d" ]]; then
    mkdir -p "$STAGE/usr/$d"; cp -a "$STAGE/$d/." "$STAGE/usr/$d/"; rm -rf "${STAGE:?}/$d"
  fi
done
# TensorOS tools shared with stage 1 (they run unchanged under systemd) ...
SHARED="usr/bin/tensor usr/lib/tensoros/tensor-modeld usr/lib/tensoros/tensor-compute
  usr/lib/tensoros/tensor-inferenced usr/lib/tensoros/tensor-bench usr/lib/tensoros/tensor-envdetect usr/lib/tensoros/tensor-console
  usr/lib/tensoros/tensor-svc usr/share/tensoros/tensoros.conf.default etc/tensoros-banner etc/hostname etc/hosts"
for f in $SHARED; do
  install -D -m 0644 "$REPO_DIR/rootfs_overlay/$f" "$STAGE/$f"
done
install -D -m 0644 "$REPO_DIR/rootfs_overlay/etc/sv/tensor-sshd/run" "$STAGE/usr/lib/tensoros/tensor-sshd"
# ... and the Debian base's own files (systemd units, fstab, NetworkManager).
(umask 022 && cp -r --no-preserve=mode,ownership "$REPO_DIR/debian/overlay/." "$STAGE/")
# Edited on Windows: no CRLFs; NTFS keeps no execute bits, so set them here.
find "$STAGE/etc" "$STAGE/usr/bin/tensor" "$STAGE/usr/lib/tensoros" "$STAGE/usr/share/tensoros" -type f \
  ! -name '*.so*' -exec sed -i 's/\r$//' {} +
chmod 0755 "$STAGE/usr/bin/tensor" "$STAGE"/usr/lib/tensoros/tensor-* "$STAGE/etc/NetworkManager/dispatcher.d/50-tensoros"
chmod 0644 "$STAGE/usr/lib/tensoros/tensor-svc"
mkdir -p "$STAGE/data"
# NVIDIA's kernel modules for this exact kernel, signed with the TensorOS key
# (05_nvidia.sh), and the key's public certificate, for `tensor nvidia enroll`.
cp -a "$NVMOD/lib/." "$STAGE/usr/lib/"
install -D -m 0644 "$SB_KEY.cer" "$STAGE/usr/share/tensoros/TensorOS-key.cer"
# The status screen owns tty1 (a shell is one key away there); other VTs keep getty.
mkdir -p "$STAGE/etc/systemd/system"
ln -sf /dev/null "$STAGE/etc/systemd/system/getty@tty1.service"

# --- 2. Debian rootfs (rootless) + our files -------------------------------------------------
mapfile -t PKGS < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$PKG_FILE" | grep -v '^$')
# D3: the desktop (DESKTOP=0 builds the headless D1 system). The desktop user
# "tensor" (no password; auto-login), graphical boot by default; the text
# status screen sits on tty2 (Ctrl+Alt+F2), or tty1 in text mode.
DESKTOP="${DESKTOP:-1}"
if [[ "$DESKTOP" == 1 ]]; then
  mapfile -t -O "${#PKGS[@]}" PKGS < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$REPO_DIR/configs/debian/packages-desktop.txt" | grep -v '^$')
  DESKTOP_HOOK='chroot "$1" sh -c "useradd -m -s /bin/bash -G video,render,input,netdev tensor && passwd -d tensor >/dev/null && chmod 0440 /etc/sudoers.d/tensoros && systemctl enable greetd.service && systemctl set-default graphical.target"'
else
  rm -rf "$STAGE/etc/greetd" "$STAGE/etc/xdg/labwc" "$STAGE/etc/xdg/waybar" "$STAGE/etc/sudoers.d" "$STAGE/usr/lib/firefox-esr"
  DESKTOP_HOOK='chroot "$1" systemctl enable tensor-console@tty1.service'
fi
# The kernel the NVIDIA modules were built for, exactly (not just "the newest").
for i in "${!PKGS[@]}"; do [[ "${PKGS[$i]}" == linux-image-amd64 ]] && PKGS[$i]="linux-image-$KREL"; done
log "Building Debian $DEB_SUITE rootfs with ${#PKGS[@]} packages (mmdebstrap, rootless)"
rm -f "$TAR"
mmdebstrap \
  --mode=unshare --variant=minbase \
  --components="${DEB_COMPONENTS// /,}" \
  --keyring="$PUB_KEYRING" \
  --aptopt='APT::Install-Recommends "false"' \
  --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-include=/usr/share/doc/*/copyright' \
  --dpkgopt='path-exclude=/usr/share/man/*' --dpkgopt='path-exclude=/usr/share/info/*' \
  --dpkgopt='path-exclude=/usr/share/locale/*' --dpkgopt='path-include=/usr/share/locale/locale.alias' \
  --include="$(IFS=,; echo "${PKGS[*]}")" \
  --customize-hook="sync-in $STAGE /" \
  --customize-hook="find \"\$1\" -xdev -uid $(id -u) -exec chown -h 0:0 {} +" \
  --customize-hook="sh \"$REPO_DIR/scripts/rootfs-hooks/prune-mesa.sh\" \"\$1\"" \
  --customize-hook='chroot "$1" ldconfig' \
  --customize-hook="chroot \"\$1\" depmod -a $KREL" \
  --customize-hook='chroot "$1" systemctl enable tensor-expand.service tensor-boot.service tensor-inferenced.service tensor-ready.service tensor-console@tty2.service tensor-selftest.service NetworkManager.service' \
  --customize-hook="$DESKTOP_HOOK" \
  --customize-hook='chroot "$1" update-initramfs -u -k all' \
  --customize-hook='chroot "$1" sh -c "for f in /usr/bin/llama-server /usr/bin/nvidia-smi /usr/lib/tensoros/ggml/*.so; do [ -e \$f ] || continue; if ldd \$f | grep -q \"not found\"; then echo \"MISSING LIBS for \$f:\"; ldd \$f | grep \"not found\"; exit 1; fi; done"' \
  --customize-hook='rm -rf "$1"/var/cache/apt/* "$1"/var/lib/apt/lists/* "$1"/var/log/*' \
  --customize-hook="copy-out /boot $OUT/" \
  "$DEB_SUITE" "$TAR" \
  "deb $DEB_MIRROR $DEB_SUITE $DEB_COMPONENTS" \
  "deb $DEB_MIRROR $DEB_SUITE-updates $DEB_COMPONENTS" \
  "deb $DEB_SECURITY $DEB_SUITE-security $DEB_COMPONENTS" \
  > "$OUT/mmdebstrap.log" 2>&1 \
  || { tail -n 30 "$OUT/mmdebstrap.log" >&2; die "mmdebstrap failed (log: $OUT/mmdebstrap.log)"; }

# --- 3. Kernel, initramfs, SquashFS ------------------------------------------------------------
k=$(ls "$OUT"/boot/vmlinuz-* 2>/dev/null | sort -V | tail -1)
i=$(ls "$OUT"/boot/initrd.img-* 2>/dev/null | sort -V | tail -1)
[[ -f "$k" && -f "$i" ]] || die "No kernel or initramfs in the image's /boot"
cp "$k" "$OUT/vmlinuz"; cp "$i" "$OUT/initrd.img"
basename "$k" | sed 's/^vmlinuz-//' > "$OUT/kernel.release"
[[ "$(cat "$OUT/kernel.release")" == "$KREL" ]] || die "Image kernel $(cat "$OUT/kernel.release") doesn't match the NVIDIA modules' $KREL"
rm -rf "$OUT/boot"
log "Packing the read-only OS image (SquashFS, zstd)"
rm -f "$OUT/filesystem.squashfs"
sqfstar -comp zstd -Xcompression-level 15 -quiet "$OUT/filesystem.squashfs" < "$TAR" \
  || die "sqfstar failed"
rm -f "$TAR"
pkg_lock "$OUT/filesystem.squashfs" "$OUT/packages.lock" || warn "could not list the image's packages"
(cd "$OUT" && sha256sum filesystem.squashfs vmlinuz initrd.img > SHA256SUMS.build)
log "Done: $OUT/filesystem.squashfs ($(du -h "$OUT/filesystem.squashfs" | cut -f1)), kernel $(cat "$OUT/kernel.release"), Debian $DEB_SUITE"
