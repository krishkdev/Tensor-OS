#!/usr/bin/env bash
# Phase 3: build the TensorOS root filesystem from Ubuntu 24.04 packages.
#
#   Ubuntu noble ("essential" + configs/rootfs-packages.txt), built rootless
#   with mmdebstrap in a user namespace
#   + kernel-stage (01b_stage_modules.sh: driver modules + their firmware)
#   + nvidia-stage (04_build_nvidia.sh) + llama-stage (05_build_llama.sh)
#   + rootfs_overlay/ (our /init, services, config template)
#   -> $BUILD_DIR/rootfs.squashfs   (read-only, zstd; goes on the TENSOROS partition
#                                    as tensoros/rootfs.squashfs; see stage1/init)
#
# No systemd: our /init is PID 1. The image is never written at runtime; a RAM
# overlay holds runtime changes.
#
# Needs: mmdebstrap, uidmap, squashfs-tools (sqfstar), and entries for your user
# in /etc/subuid + /etc/subgid (Ubuntu creates them for normal users).
#
# Environment overrides:
#   BUILD_DIR, JOBS        see common.sh
#   SUITE                  Ubuntu release (default noble; must match the build host's
#                          glibc, since llama-server is compiled there)
#   MIRROR                 default http://archive.ubuntu.com/ubuntu
#   STAGES                 component stages to merge (default "kernel-stage nvidia-stage llama-stage")

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SUITE="${SUITE:-noble}"
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.ubuntu.com/ubuntu}"
STAGES="${STAGES-kernel-stage nvidia-stage llama-stage}"
OVERLAY="$REPO_DIR/rootfs_overlay"
PKG_FILE="$REPO_DIR/configs/rootfs-packages.txt"
STAGE="$BUILD_DIR/rootfs-stage"     # our files, merged into the image by mmdebstrap
TAR="$BUILD_DIR/rootfs.tar"
OUT="$BUILD_DIR/rootfs.squashfs"

for t in mmdebstrap sqfstar newuidmap; do
  command -v "$t" >/dev/null || die "$t not found. Install: sudo apt install -y mmdebstrap squashfs-tools uidmap"
done
grep -q "^$USER:" /etc/subuid && grep -q "^$USER:" /etc/subgid \
  || die "No /etc/subuid or /etc/subgid entry for $USER (needed for rootless builds)"
[[ -x "$BUILD_DIR/busybox-static" ]] || die "Missing $BUILD_DIR/busybox-static; run scripts/02b_build_initramfs.sh first"
[[ -f "$BUILD_DIR/kernel.release" ]] || die "Missing $BUILD_DIR/kernel.release; run scripts/01_build_kernel.sh first"
KREL=$(cat "$BUILD_DIR/kernel.release")

. /etc/os-release
[[ "$VERSION_CODENAME" == "$SUITE" ]] || warn "Build host is $VERSION_CODENAME but the image is $SUITE: binaries compiled here may not match the image's libraries"

# --- 1. Stage our files (recreated every run) ------------------------------------------
log "Staging TensorOS files"
rm -rf "$STAGE"
mkdir -p "$STAGE"
for s in $STAGES; do
  if [[ -d "$BUILD_DIR/$s" ]]; then
    log "  + $s ($(du -sh "$BUILD_DIR/$s" | cut -f1))"
    cp -a "$BUILD_DIR/$s/." "$STAGE/"
  else
    warn "  $s not built yet; image will not include it"
  fi
done
# The repo lives on NTFS, which keeps no Linux permissions: WSL shows every file
# there as 777. Copy without those modes (umask defaults apply: dirs 755, files
# 644) and set execute bits explicitly below. Never let world-writable files in.
(umask 022 && cp -r --no-preserve=mode,ownership "$OVERLAY/." "$STAGE/")
find "$STAGE" -name '.gitkeep' -delete
# Standard libraries come from Ubuntu packages only (configs/rootfs-packages.txt).
# The stages may carry host copies (05_build_llama.sh stages libgomp, libssl,
# libcrypto); copying those over the package files would break the packages'
# symlinks, so keep only the NVIDIA and CUDA libraries Ubuntu doesn't ship.
for libdir in "$STAGE/usr/lib/x86_64-linux-gnu" "$STAGE/lib/x86_64-linux-gnu"; do
  [[ -d "$libdir" ]] || continue
  find "$libdir" -maxdepth 1 \( -type f -o -type l \) -name 'lib*.so*' \
    ! -name 'libcuda*' ! -name 'libnvidia-*' ! -name 'libcudart*' ! -name 'libcublas*' \
    ! -name 'libllama*' ! -name 'libggml*' ! -name 'libmtmd*' \
    -printf '  dropping %f (provided by Ubuntu packages)\n' -delete
done

# Ubuntu has a merged /usr: /lib, /lib64, /bin, /sbin are symlinks into /usr.
# Copying a real "lib/" directory over them would replace the symlink and break
# the system, so move staged files to their /usr locations first.
for d in lib lib64 bin sbin; do
  if [[ -d "$STAGE/$d" && ! -L "$STAGE/$d" ]]; then
    mkdir -p "$STAGE/usr/$d"
    cp -a "$STAGE/$d/." "$STAGE/usr/$d/"
    rm -rf "${STAGE:?}/$d"
  fi
done
# The repo may have been edited on Windows: strip CRLFs from overlay files (all
# text) and set execute bits explicitly (NTFS doesn't keep them).
(cd "$OVERLAY" && find . -type f ! -name '.gitkeep') | while read -r f; do sed -i 's/\r$//' "$STAGE/$f"; done
chmod 0755 "$STAGE/init" "$STAGE/usr/share/udhcpc/default.script" "$STAGE"/usr/lib/tensoros/tensor-* "$STAGE/usr/bin/tensor"
find "$STAGE/etc/sv" -type f \( -name run -o -name finish \) -exec chmod 0755 {} +
# Static BusyBox for the few things Ubuntu has no package for in our setup:
# cttyhack (console job control) and poweroff/reboot without an init system.
install -D -m 0755 "$BUILD_DIR/busybox-static" "$STAGE/usr/lib/tensoros/busybox"
mkdir -p "$STAGE/usr/sbin"
for a in poweroff reboot halt; do ln -sf ../lib/tensoros/busybox "$STAGE/usr/sbin/$a"; done
# Mount points used by stage 1 and /init.
mkdir -p "$STAGE/tensoros/boot" "$STAGE/tensoros/lower" "$STAGE/tensoros/rw" "$STAGE/data"
echo "$SUITE" > "$STAGE/etc/tensoros-base"

# --- 2. Build the Ubuntu rootfs (rootless) + merge our files -------------------------------
mapfile -t PKGS < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$PKG_FILE" | grep -v '^$')
log "Building Ubuntu $SUITE rootfs with ${#PKGS[@]} extra packages (mmdebstrap, rootless)"
rm -f "$TAR"
mmdebstrap \
  --mode=unshare \
  --variant=essential \
  --components=main,universe \
  --aptopt='APT::Install-Recommends "false"' \
  --dpkgopt='path-exclude=/usr/share/doc/*' \
  --dpkgopt='path-include=/usr/share/doc/*/copyright' \
  --dpkgopt='path-exclude=/usr/share/man/*' \
  --dpkgopt='path-exclude=/usr/share/info/*' \
  --dpkgopt='path-exclude=/usr/share/locale/*' \
  --dpkgopt='path-include=/usr/share/locale/locale.alias' \
  --include="$(IFS=,; echo "${PKGS[*]}")" \
  --customize-hook="sync-in $STAGE /" \
  --customize-hook="find \"\$1\" -xdev -uid $(id -u) -exec chown -h 0:0 {} +" \
  --customize-hook="sh \"$REPO_DIR/scripts/rootfs-hooks/prune-mesa.sh\" \"\$1\"" \
  --customize-hook='chroot "$1" ldconfig' \
  --customize-hook="chroot \"\$1\" depmod -a $KREL" \
  --customize-hook='chroot "$1" sh -c "for f in /usr/bin/llama-server /usr/bin/nvidia-smi /usr/lib/tensoros/ggml/*.so; do [ -e \$f ] || continue; if ldd \$f | grep -q \"not found\"; then echo \"MISSING LIBS for \$f:\"; ldd \$f | grep \"not found\"; exit 1; fi; done"' \
  --customize-hook='rm -rf "$1"/var/cache/apt/* "$1"/var/lib/apt/lists/* "$1"/var/log/*' \
  "$SUITE" "$TAR" \
  "deb $MIRROR $SUITE main universe" \
  "deb $MIRROR $SUITE-updates main universe" \
  "deb $SECURITY_MIRROR $SUITE-security main universe" \
  > "$BUILD_DIR/mmdebstrap.log" 2>&1 \
  || { tail -n 30 "$BUILD_DIR/mmdebstrap.log" >&2; die "mmdebstrap failed (log: $BUILD_DIR/mmdebstrap.log)"; }

# --- 3. Sanity checks on the result ----------------------------------------------------------
log "Checking the image contents"
listing="$BUILD_DIR/rootfs.list"
tar -tvf "$TAR" > "$listing"
for p in ./init ./usr/lib/tensoros/tensor-modeld ./usr/lib/tensoros/busybox ./usr/bin/runsvdir ./usr/sbin/udhcpc ./usr/sbin/insmod ./usr/sbin/poweroff; do
  grep -q " ${p}\( \|$\)" "$listing" || die "Image is missing $p"
done
# Every command /init, tensor-modeld, tensor-inferenced and the udhcpc script
# run must exist in the image (a missing one, e.g. `mount`, otherwise shows up
# only at boot as a confusing half-working system).
NEEDED_CMDS="sh bash mount umount mountpoint awk sed grep cut tr head od cat cp mv rm mkdir touch ln
  date sleep basename df free pidof kill dmesg findfs blkid mknod insmod hostname ip udhcpc
  wget curl sha256sum runsvdir runsv sv svlogd setsid poweroff reboot
  modprobe lspci lsusb xargs sort
  wpa_supplicant wpa_cli iw hostapd
  dropbear dbclient dropbearkey dropbearconvert jq nano tensor vulkaninfo
  sfdisk partx mkfs.exfat diff du"
missing_cmds=""
for c in $NEEDED_CMDS; do
  grep -Eq " \./usr/(s?bin)/$c( |$)" "$listing" || missing_cmds="$missing_cmds $c"
done
[[ -z "$missing_cmds" ]] || die "Commands missing from the image:$missing_cmds (add their packages to configs/rootfs-packages.txt)"
for s in $STAGES; do
  case "$s" in
    kernel-stage) grep -q " ./usr/lib/modules/$KREL/modules.alias.bin$" "$listing" || die "Image has no module index for $KREL (depmod)"
                  grep -q '/r8169\.ko$' "$listing" || die "Image is missing the r8169 driver module" ;;
    nvidia-stage) grep -q 'libcuda.so.1' "$listing" || die "Image is missing libcuda" ;;
    llama-stage)  grep -q ' ./usr/bin/llama-server$' "$listing" || die "Image is missing llama-server"
                  grep -q ' ./usr/lib/tensoros/ggml/libggml-cpu-x64\.so$' "$listing" || die "Image is missing the ggml CPU backends"
                  grep -q ' ./usr/lib/tensoros/ggml/libggml-cuda\.so$' "$listing" || die "Image is missing the ggml CUDA backend"
                  grep -q ' ./usr/lib/tensoros/ggml/libggml-vulkan\.so$' "$listing" || die "Image is missing the ggml Vulkan backend"
                  grep -Eq ' ./usr/share/vulkan/icd.d/radeon_icd[^ ]*\.json$' "$listing" && grep -Eq ' ./usr/share/vulkan/icd.d/intel_icd[^ ]*\.json$' "$listing" \
                    || die "Image is missing Mesa's AMD/Intel Vulkan drivers"
                  grep -q ' ./usr/share/tensoros/vulkan-test/lvp_icd.json$' "$listing" || die "Image is missing the self-test software Vulkan"
                  grep -q ' ./usr/share/vulkan/icd.d/lvp' "$listing" && die "Software Vulkan (lavapipe) is visible to the Vulkan loader"
                  true ;;
  esac
done
# A few base packages ship systemd unit files and libsystemd0; harmless, since
# nothing runs them. The systemd init itself must not be installed.
grep -Eq ' \./var/lib/dpkg/info/systemd(-sysv)?\.list$' "$listing" && die "The systemd package got installed (pulled in by a dependency?)"
# No world-writable files or directories outside the usual sticky tmp dirs.
ww=$(awk '$1 ~ /^[-d].......w/ && $6 !~ /^\.\/(tmp|var\/tmp|var\/lock|run\/lock)\/$/ {print $1, $6}' "$listing" | head -5)
[[ -z "$ww" ]] || die "World-writable paths in the image:"$'\n'"$ww"
# The merged-/usr symlinks must have survived merging our files.
for l in lib bin sbin; do
  grep -q " ./$l -> usr/$l$" "$listing" || die "/$l is no longer a symlink to usr/$l (merged /usr broken)"
done
# Our files must be owned by root inside the image, not by the build user.
bad=$(awk -v u="$(id -u)" '$2 ~ ("^" u "/") || $2 ~ ("/" u "$") {print $1, $2, $6}' "$listing" | head -5)
[[ -z "$bad" ]] || die "TensorOS files not owned by root in the image:"$'\n'"$bad"

# --- 4. Pack as SquashFS -------------------------------------------------------------------
# sqfstar reads the tarball directly, keeping its ownership and permissions (no root needed).
log "Packing $OUT (zstd)"
rm -f "$OUT"
sqfstar -comp zstd -Xcompression-level 15 -b 1M -quiet "$OUT" < "$TAR" > "$BUILD_DIR/sqfstar.log" 2>&1 \
  || { tail -n 20 "$BUILD_DIR/sqfstar.log" >&2; die "sqfstar failed"; }
rm -f "$TAR"
pkg_lock "$OUT" "$BUILD_DIR/rootfs.packages.lock" || warn "could not list the image's packages"
sha256sum "$OUT" | sed "s|  .*/|  |" > "$OUT.sha256"

log "Done: $OUT ($(du -h "$OUT" | cut -f1)), Ubuntu $SUITE + ${#PKGS[@]} packages + ${STAGES:-no stages}"
