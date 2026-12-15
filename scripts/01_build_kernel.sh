#!/usr/bin/env bash
# Phase 1, step 1: build a stripped Linux LTS kernel (bzImage) for TensorOS.
#
# Idempotent: re-running reuses the existing source tree and only rebuilds
# what changed.
#
# Environment overrides:
#   BUILD_DIR       build root (default ~/tensoros-build, must be on WSL ext4)
#   KERNEL_BRANCH   stable branch to clone (default linux-6.6.y)
#   KERNEL_REPO     git URL (default kernel.org stable tree)
#   UPDATE=1        pull the latest commit on KERNEL_BRANCH before building
#   KERNEL_COMMIT   full commit id to build exactly (fetched by id; the branch
#                   head otherwise moves). The commit built is always recorded
#                   in $BUILD_DIR/kernel.commit.
#   SOURCE_DATE_EPOCH  if set, the kernel's build timestamp/user/host are fixed
#                   (KBUILD_BUILD_*) so the version banner doesn't vary
#   JOBS            parallel make jobs (default nproc)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

KERNEL_BRANCH="${KERNEL_BRANCH:-linux-6.6.y}"
KERNEL_REPO="${KERNEL_REPO:-https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git}"
KSRC="$BUILD_DIR/linux"
FRAGMENT="$REPO_DIR/configs/kernel.fragment"
SB_KEY_PEM="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}.pem"

[[ -f "$FRAGMENT" ]] || die "Missing $FRAGMENT"

# --- 1. Fetch source (shallow) ------------------------------------------------
if [[ ! -d "$KSRC/.git" ]]; then
  log "Cloning $KERNEL_BRANCH (shallow) into $KSRC"
  git clone --depth 1 --branch "$KERNEL_BRANCH" "$KERNEL_REPO" "$KSRC"
elif [[ "${UPDATE:-0}" == "1" ]]; then
  log "Updating $KSRC to the latest $KERNEL_BRANCH"
  git -C "$KSRC" fetch --depth 1 origin "$KERNEL_BRANCH"
  git -C "$KSRC" reset --hard FETCH_HEAD
else
  log "Reusing existing source in $KSRC (set UPDATE=1 to pull)"
fi

if [[ -n "${KERNEL_COMMIT:-}" ]]; then
  [[ "$KERNEL_COMMIT" =~ ^[0-9a-f]{40}$ ]] || die "KERNEL_COMMIT must be a full 40-character commit id"
  if [[ "$(git -C "$KSRC" rev-parse HEAD)" != "$KERNEL_COMMIT" ]]; then
    log "Fetching kernel commit $KERNEL_COMMIT"
    git -C "$KSRC" fetch --depth 1 origin "$KERNEL_COMMIT" && git -C "$KSRC" checkout -q --detach FETCH_HEAD \
      || die "could not fetch kernel commit $KERNEL_COMMIT"
  fi
  [[ "$(git -C "$KSRC" rev-parse HEAD)" == "$KERNEL_COMMIT" ]] || die "kernel source is not at $KERNEL_COMMIT"
fi
git -C "$KSRC" rev-parse HEAD > "$BUILD_DIR/kernel.commit"
if [[ -n "${SOURCE_DATE_EPOCH:-}" ]]; then
  export KBUILD_BUILD_TIMESTAMP="$(date -u -d "@$SOURCE_DATE_EPOCH")" KBUILD_BUILD_USER=tensoros KBUILD_BUILD_HOST=tensoros
fi

cd "$KSRC"
log "Kernel version: $(make -s kernelversion) (commit $(cat "$BUILD_DIR/kernel.commit"))"

# --- 2. Configure ---------------------------------------------------------------
log "Generating x86_64_defconfig"
make -s x86_64_defconfig

log "Applying $FRAGMENT"
apply_fragment_line() {
  local line="$1" sym val
  if [[ "$line" =~ ^#\ (CONFIG_[A-Za-z0-9_]+)\ is\ not\ set$ ]]; then
    ./scripts/config --disable "${BASH_REMATCH[1]}"
  elif [[ "$line" =~ ^(CONFIG_[A-Za-z0-9_]+)=(.*)$ ]]; then
    sym="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[2]}"
    case "$val" in
      y) ./scripts/config --enable "$sym" ;;
      m) ./scripts/config --module "$sym" ;;
      \"*\") ./scripts/config --set-str "$sym" "${val:1:${#val}-2}" ;;
      *) ./scripts/config --set-val "$sym" "$val" ;;
    esac
  fi
}
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  apply_fragment_line "$line"
done < "$FRAGMENT"
# Module signing key (key + certificate), from scripts/01a_secureboot.sh. The
# kernel embeds its certificate and accepts only modules signed with it.
[[ -f "$SB_KEY_PEM" ]] || die "Missing $SB_KEY_PEM; run scripts/01a_secureboot.sh"
./scripts/config --set-str MODULE_SIG_KEY "$SB_KEY_PEM"

make -s olddefconfig

# --- 3. Verify the fragment survived Kconfig dependency resolution --------------
log "Verifying config"
fail=0
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  if [[ "$line" =~ ^#\ (CONFIG_[A-Za-z0-9_]+)\ is\ not\ set$ ]]; then
    sym="${BASH_REMATCH[1]}"
    if grep -qE "^${sym}=[ym]$" .config; then
      warn "$sym should be disabled but is $(grep -E "^${sym}=" .config)"; fail=1
    fi
  elif [[ "$line" =~ ^(CONFIG_[A-Za-z0-9_]+)=(.*)$ ]]; then
    if ! grep -qxF "$line" .config; then
      warn "Wanted '$line', got '$(grep -E "^${BASH_REMATCH[1]}=" .config || echo "${BASH_REMATCH[1]} unset")'"; fail=1
    fi
  fi
done < "$FRAGMENT"
[[ "$fail" == 0 ]] || die "Kernel config does not match $FRAGMENT (see warnings above)"

cp .config "$BUILD_DIR/kernel.config"

# --- 4. Build -------------------------------------------------------------------
# 'modules' also produces Module.symvers, which out-of-tree modules (NVIDIA)
# need to build against this kernel.
log "Building bzImage and modules with $JOBS jobs"
make -j"$JOBS" bzImage modules
[[ -f Module.symvers ]] || die "Module.symvers missing after build"

cp arch/x86/boot/bzImage "$BUILD_DIR/bzImage"
# Fresh every time, so modules dropped from the config don't linger.
rm -rf "$BUILD_DIR/kmods"
make -s modules_install INSTALL_MOD_PATH="$BUILD_DIR/kmods" INSTALL_MOD_STRIP=1 >/dev/null
# modules_install strips, then signs. MODULE_SIG_FORCE refuses any unsigned one at boot.
unsigned="$(find "$BUILD_DIR/kmods" -name '*.ko' -exec sh -c '[ -n "$(modinfo -F signer "$1")" ] || echo "$1"' _ {} \;)"
[[ -z "$unsigned" ]] || die "Unsigned kernel modules: $unsigned"
echo "$(make -s kernelrelease)" > "$BUILD_DIR/kernel.release"
log "Done: $BUILD_DIR/bzImage ($(du -h "$BUILD_DIR/bzImage" | cut -f1)), config saved to $BUILD_DIR/kernel.config"
