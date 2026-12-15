#!/usr/bin/env bash
# Reproducibility check for the parts that build without root, without a
# kernel build and without network: the stage-1 initramfs (static BusyBox +
# stage1/init, scripts/02b_build_initramfs.sh). Builds it twice in two fresh
# build directories from the same inputs and compares SHA-256s.
#
#   bash scripts/repro_check.sh [work dir]      (default: $BUILD_DIR/repro)
#
# Inputs are taken read-only from $BUILD_DIR: the BusyBox tarball (its pinned
# SHA-256 is checked by 02b) and the kernel's usr/gen_init_cpio.c. Nothing in
# $BUILD_DIR is changed. Exit 0 = identical, 1 = differ (the differing files
# are listed with diffoscope if it's installed, else cmp).
#
# Not covered (see docs/release-validation.md): the kernel, the Ubuntu/Debian
# root filesystems (package mirrors change) and the USB images.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

W="${1:-$BUILD_DIR/repro}"
BB_TAR="$BUILD_DIR/dl/busybox-${BUSYBOX_VERSION:-1.36.1}.tar.bz2"
GIC="$BUILD_DIR/linux/usr/gen_init_cpio.c"
[[ -f "$BB_TAR" ]] || die "Missing $BB_TAR (run scripts/02b_build_initramfs.sh once)"
[[ -f "$GIC" ]] || die "Missing $GIC (run scripts/01_build_kernel.sh once)"

rm -rf "$W"; mkdir -p "$W"
for run in a b; do
  d="$W/$run"
  mkdir -p "$d/dl" "$d/linux/usr"
  cp "$BB_TAR" "$d/dl/"; cp "$GIC" "$d/linux/usr/"
  log "Build $run in $d"
  BUILD_DIR="$d" bash "$REPO_DIR/scripts/02b_build_initramfs.sh" > "$W/build-$run.log" 2>&1 \
    || { tail -n 20 "$W/build-$run.log" >&2; die "build $run failed (log: $W/build-$run.log)"; }
done

rc=0
for f in initramfs.cpio.gz busybox-static; do
  ha=$(sha256sum < "$W/a/$f" | cut -d' ' -f1); hb=$(sha256sum < "$W/b/$f" | cut -d' ' -f1)
  if [[ "$ha" == "$hb" ]]; then log "IDENTICAL $f $ha"
  else
    warn "DIFFERENT $f: $ha vs $hb"; rc=1
    if command -v diffoscope >/dev/null; then diffoscope "$W/a/$f" "$W/b/$f" | head -40 || true; else cmp "$W/a/$f" "$W/b/$f" | head -3 || true; fi
  fi
done
echo "SOURCE_DATE_EPOCH used: $(grep -h . "$W"/a/busybox-*/.tensoros-epoch 2>/dev/null || echo 'n/a (02b without SOURCE_DATE_EPOCH support)')"
exit $rc
