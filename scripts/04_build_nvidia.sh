#!/usr/bin/env bash
# Phase 2: build NVIDIA's open kernel modules against our kernel and stage the
# matching userspace driver pieces for the rootfs.
#
#   -> $BUILD_DIR/nvidia-stage/   (merged into the rootfs by 02_build_rootfs.sh)
#        lib/modules/<krel>/extra/nvidia.ko, nvidia-uvm.ko
#        lib/firmware/nvidia/<ver>/gsp_*.bin, ucodes_*.bin
#        usr/lib/x86_64-linux-gnu/libcuda.so.<ver> (+ deps, .so.1 links)
#        usr/bin/nvidia-smi
#
# Blackwell GPUs (RTX 50-series) only work with the *open* kernel modules.
# Kernel modules, firmware and libcuda MUST all come from the same driver version.
#
# Idempotent: download/extract once; module build is redone only when the
# kernel or driver version changes.
#
# Environment overrides:
#   NVIDIA_VERSION   driver version (default 620.70.06)
#   NVIDIA_FW        firmware files to ship (default: the *_tu10x.bin pair for RTX 20 /
#                    Turing and the *_ga10x.bin pair for Ampere and newer incl. Blackwell).
#                    Check with: modinfo -F firmware nvidia.ko

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

NVIDIA_VERSION="${NVIDIA_VERSION:-620.70.06}"
NVIDIA_FW="${NVIDIA_FW:-gsp_tu10x.bin ucodes_tu10x.bin gsp_ga10x.bin ucodes_ga10x.bin}"
RUN_NAME="NVIDIA-Linux-x86_64-${NVIDIA_VERSION}.run"
URL="https://download.nvidia.com/XFree86/Linux-x86_64/${NVIDIA_VERSION}/${RUN_NAME}"

KSRC="$BUILD_DIR/linux"
DL_DIR="$BUILD_DIR/dl"
NV_SRC="$BUILD_DIR/nvidia-${NVIDIA_VERSION}"
STAGE="$BUILD_DIR/nvidia-stage"
LIBDIR_REL="usr/lib/x86_64-linux-gnu"
SB_KEY_PEM="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}.pem"

[[ -f "$KSRC/Module.symvers" ]] || die "Kernel not built with modules; run scripts/01_build_kernel.sh first"
[[ -f "$SB_KEY_PEM" && -f "$KSRC/certs/signing_key.x509" ]] || die "No module signing key; run scripts/01a_secureboot.sh, then 01_build_kernel.sh"
KREL="$(cat "$BUILD_DIR/kernel.release")"
mkdir -p "$DL_DIR"

# --- 1. Download + verify -----------------------------------------------------------
run="$DL_DIR/$RUN_NAME"
if [[ ! -f "$run" ]]; then
  log "Downloading NVIDIA driver $NVIDIA_VERSION"
  curl -fsSL --retry 3 -o "$run.part" "$URL"
  mv "$run.part" "$run"
fi

sumfile="$DL_DIR/$RUN_NAME.sha256sum"
if [[ ! -f "$sumfile" ]]; then
  curl -fsSL -o "$sumfile" "$URL.sha256sum" || rm -f "$sumfile"
fi
if [[ -f "$sumfile" ]]; then
  expected="$(awk '{print $1}' "$sumfile")"
  echo "$expected  $run" | sha256sum -c --quiet - || die "Checksum mismatch for $run (delete it to re-download)"
  log "Checksum OK (published by NVIDIA)"
else
  warn "NVIDIA published no checksum for $RUN_NAME; recording it (trust on first use)"
  sha256sum "$run" | awk '{print $1"  '"$RUN_NAME"'"}' > "$sumfile"
fi

# --- 2. Extract ---------------------------------------------------------------------
if [[ ! -d "$NV_SRC/kernel-open" ]]; then
  log "Extracting driver package"
  rm -rf "$NV_SRC"
  sh "$run" --extract-only --target "$NV_SRC" >/dev/null
fi
[[ -d "$NV_SRC/kernel-open" ]] || die "No kernel-open/ in the driver package"

# --- 3. Build the open kernel modules -------------------------------------------------
stamp="$NV_SRC/.built-for-$KREL"
if [[ ! -f "$stamp" || "$KSRC/Module.symvers" -nt "$stamp" ]]; then
  log "Building NVIDIA open kernel modules for $KREL with $JOBS jobs"
  make -C "$NV_SRC/kernel-open" -j"$JOBS" SYSSRC="$KSRC" SYSOUT="$KSRC" modules \
    > "$BUILD_DIR/nvidia-build.log" 2>&1 \
    || { tail -n 40 "$BUILD_DIR/nvidia-build.log" >&2; die "NVIDIA module build failed (log: $BUILD_DIR/nvidia-build.log)"; }
  touch "$stamp"
else
  log "NVIDIA modules already built for $KREL"
fi

for m in nvidia nvidia-uvm; do
  ko="$NV_SRC/kernel-open/$m.ko"
  [[ -f "$ko" ]] || die "Missing $ko"
  vermagic="$(modinfo -F vermagic "$ko" | awk '{print $1}')"
  [[ "$vermagic" == "$KREL" ]] || die "$m.ko built for '$vermagic', expected '$KREL'"
done

# --- 4. Stage everything the rootfs needs (recreated every run) ----------------------
log "Staging into $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/lib/modules/$KREL/extra" "$STAGE/lib/firmware/nvidia/$NVIDIA_VERSION" \
         "$STAGE/$LIBDIR_REL" "$STAGE/usr/bin"

# Kernel modules (compute only: nvidia + nvidia-uvm; no modeset/drm, there's no display).
for m in nvidia nvidia-uvm; do
  install -m 0644 "$NV_SRC/kernel-open/$m.ko" "$STAGE/lib/modules/$KREL/extra/$m.ko"
  strip --strip-debug "$STAGE/lib/modules/$KREL/extra/$m.ko"
  # Sign after stripping (stripping drops the signature). The kernel only loads
  # modules signed with the key it was built with (CONFIG_MODULE_SIG_FORCE).
  "$KSRC/scripts/sign-file" sha256 "$SB_KEY_PEM" "$KSRC/certs/signing_key.x509" \
    "$STAGE/lib/modules/$KREL/extra/$m.ko" || die "Signing $m.ko failed"
  ref="$(find "$BUILD_DIR/kmods" -name '*.ko' -print -quit)"
  [[ -n "$ref" && "$(modinfo -F sig_key "$STAGE/lib/modules/$KREL/extra/$m.ko")" == "$(modinfo -F sig_key "$ref")" ]] \
    || die "$m.ko is not signed with the kernel's key"
done

# GSP firmware + microcode images: the open modules can't run the GPU without them.
for fw in $NVIDIA_FW; do
  [[ -f "$NV_SRC/firmware/$fw" ]] || die "Missing firmware $NV_SRC/firmware/$fw"
  install -m 0644 "$NV_SRC/firmware/$fw" "$STAGE/lib/firmware/nvidia/$NVIDIA_VERSION/$fw"
done
# Guard against driver updates adding firmware we don't ship: every non-Turing
# file nvidia.ko declares must be staged (Turing files only if requested).
while read -r fwpath; do
  case "$fwpath" in *_tu10x.bin) [[ " $NVIDIA_FW " == *" $(basename "$fwpath") "* ]] || continue ;; esac
  [[ -f "$STAGE/lib/firmware/$fwpath" ]] || die "nvidia.ko needs firmware $fwpath, not in NVIDIA_FW"
done < <(modinfo -F firmware "$NV_SRC/kernel-open/nvidia.ko")

# Userspace: libcuda (CUDA driver API), the PTX JIT compiler it loads, and NVML
# for nvidia-smi. Plus any other libnvidia-* they link against.
stage_lib() {  # stage_lib <file-in-NV_SRC>; creates .so.1 and .so links
  local f="$1" base soname
  [[ -f "$NV_SRC/$f" ]] || die "Missing $NV_SRC/$f"
  install -m 0755 "$NV_SRC/$f" "$STAGE/$LIBDIR_REL/$f"
  soname="$(readelf -d "$NV_SRC/$f" | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')"
  [[ -n "$soname" && "$soname" != "$f" ]] && ln -sf "$f" "$STAGE/$LIBDIR_REL/$soname"
  base="${f%%.so.*}.so"
  ln -sf "${soname:-$f}" "$STAGE/$LIBDIR_REL/$base"
}
queue=(libcuda.so.$NVIDIA_VERSION libnvidia-ptxjitcompiler.so.$NVIDIA_VERSION libnvidia-ml.so.$NVIDIA_VERSION)
declare -A seen=()
while ((${#queue[@]})); do
  f="${queue[0]}"; queue=("${queue[@]:1}")
  [[ -n "${seen[$f]:-}" ]] && continue
  seen[$f]=1
  stage_lib "$f"
  # Follow NEEDED entries that are other NVIDIA driver libraries.
  while read -r dep; do
    cand="${dep%%.so*}.so.$NVIDIA_VERSION"
    [[ -f "$NV_SRC/$cand" ]] && queue+=("$cand")
  done < <(readelf -d "$NV_SRC/$f" | sed -n 's/.*(NEEDED).*\[\(libnvidia-[^]]*\)\].*/\1/p')
done

install -m 0755 "$NV_SRC/nvidia-smi" "$STAGE/usr/bin/nvidia-smi"
# NVIDIA's license allows redistributing the driver with Linux only with the
# binaries unmodified (they are: installed as-is above) and with the license
# agreement given to every recipient: it ships in the image and on the stick.
install -D -m 0644 "$NV_SRC/LICENSE" "$STAGE/usr/share/doc/nvidia-driver/LICENSE"
echo "$NVIDIA_VERSION" > "$STAGE/lib/firmware/nvidia/VERSION"

# --- 5. Sanity: every staged binary's non-NVIDIA deps must be plain glibc libs -------
missing=0
for f in "$STAGE/$LIBDIR_REL"/*.so.* "$STAGE/usr/bin/nvidia-smi"; do
  [[ -L "$f" ]] && continue
  while read -r dep; do
    case "$dep" in
      libnvidia-*|libcuda*) [[ -e "$STAGE/$LIBDIR_REL/$dep" ]] || { warn "$(basename "$f") needs $dep (not staged)"; missing=1; } ;;
      libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|ld-linux*|libgcc_s.so*|libstdc++.so*) ;;
      *) warn "$(basename "$f") needs $dep, which the rootfs may not provide"; missing=1 ;;
    esac
  done < <(readelf -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\].*/\1/p')
done
[[ "$missing" == 0 ]] || die "Unresolved library dependencies (see warnings)"

log "Done: NVIDIA $NVIDIA_VERSION for kernel $KREL, staged $(du -sh "$STAGE" | cut -f1)"
du -sh "$STAGE"/lib/modules "$STAGE"/lib/firmware "$STAGE/$LIBDIR_REL" "$STAGE/usr/bin" | sed 's|'"$STAGE"'/||'
