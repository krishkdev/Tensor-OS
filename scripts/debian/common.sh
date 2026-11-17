#!/usr/bin/env bash
# Shared settings for the Debian-base build scripts (scripts/debian/). Source it.
#
# Trust chain for Debian's packages, with no blind trust anywhere:
#   the build host's apt (Ubuntu, signed) -> Ubuntu's debian-archive-keyring
#   (Debian 12 keys) -> Debian 12's index (verified with them) -> Debian 12's
#   updated debian-archive-keyring, which carries the Debian 13 keys -> every
#   Debian 13 package (verified by apt and mmdebstrap with those keys).

source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"

DEB_SUITE="${DEB_SUITE:-trixie}"
DEB_MIRROR="${DEB_MIRROR:-http://deb.debian.org/debian}"
DEB_SECURITY="${DEB_SECURITY:-http://security.debian.org/debian-security}"
DEB_COMPONENTS="main contrib non-free non-free-firmware"
KEYRING_DIR="$BUILD_DIR/cache/debian-keyring"
DEB_KEYRING="$KEYRING_DIR/trixie/usr/share/keyrings/debian-archive-keyring.gpg"

# Private apt (no root, doesn't touch the host's apt): apt_private <dir> <sources> <apt-get args...>
apt_private() {
  local d=$1 src=$2; shift 2
  mkdir -p "$d"/lists/partial "$d"/cache/archives/partial "$d"/etc/preferences.d
  printf '%s\n' "$src" > "$d/etc/sources.list"
  apt-get -q -o Dir::Etc::SourceList="$d/etc/sources.list" -o Dir::Etc::SourceParts=/dev/null \
    -o Dir::Etc::Preferences=/dev/null -o Dir::Etc::PreferencesParts="$d/etc/preferences.d" \
    -o Dir::State::Lists="$d/lists" -o Dir::Cache="$d/cache" -o Dir::State::status=/dev/null \
    -o Debug::NoLocking=1 -o APT::Architecture=amd64 "$@"
}

debian_keyring() {   # ensures $DEB_KEYRING (Debian 13 keys), verified as described above
  [[ -s "$DEB_KEYRING" ]] && return 0
  log "Getting Debian's archive keys (verified through Ubuntu's and Debian 12's signatures)"
  mkdir -p "$KEYRING_DIR"
  local u="$KEYRING_DIR/ubuntu"
  if [[ ! -s "$u/usr/share/keyrings/debian-archive-keyring.gpg" ]]; then
    (cd "$KEYRING_DIR" && rm -f debian-archive-keyring_*.deb && apt-get download -q debian-archive-keyring >/dev/null) \
      || die "apt-get download debian-archive-keyring (from the host's Ubuntu archive) failed"
    rm -rf "$u"; dpkg-deb -x "$KEYRING_DIR"/debian-archive-keyring_*.deb "$u"
  fi
  local src="deb [signed-by=$u/usr/share/keyrings/debian-archive-keyring.gpg] $DEB_MIRROR bookworm main
deb [signed-by=$u/usr/share/keyrings/debian-archive-keyring.gpg] $DEB_MIRROR bookworm-updates main"
  apt_private "$KEYRING_DIR/apt" "$src" update >/dev/null || die "apt update (Debian 12, verified) failed"
  mkdir -p "$KEYRING_DIR/dl"; rm -f "$KEYRING_DIR"/dl/*.deb
  (cd "$KEYRING_DIR/dl" && apt_private "$KEYRING_DIR/apt" "$src" download debian-archive-keyring >/dev/null) \
    || die "downloading Debian's keyring package failed"
  rm -rf "$KEYRING_DIR/trixie"; dpkg-deb -x "$KEYRING_DIR"/dl/debian-archive-keyring_*.deb "$KEYRING_DIR/trixie"
  [[ -s "$KEYRING_DIR/trixie/usr/share/keyrings/debian-archive-trixie-stable.gpg" ]] \
    || die "Debian's keyring has no Debian 13 (trixie) keys"
  # One keyring file with every key apt may need (the archive and security keys).
  cat "$KEYRING_DIR"/trixie/usr/share/keyrings/debian-archive-trixie-*.gpg \
      "$KEYRING_DIR"/trixie/usr/share/keyrings/debian-archive-bookworm-*.gpg > "$DEB_KEYRING.tmp"
  mv "$DEB_KEYRING.tmp" "$DEB_KEYRING"
}

# mmdebstrap (rootless) runs apt as a mapped user that can't read the home
# directory (mode 750), so it needs the keyring somewhere world-readable. These
# are public keys; the copy is refreshed from the verified one on every build.
deb_keyring_public() {
  debian_keyring
  local d="/tmp/tensoros-keyring-$(id -u)"
  mkdir -p "$d" && chmod 755 "$d"
  install -m 644 "$DEB_KEYRING" "$d/debian-archive-keyring.gpg"
  echo "$d/debian-archive-keyring.gpg"
}

# Debian 13 package sources, verified with $DEB_KEYRING.
deb_sources() {
  echo "deb [signed-by=$DEB_KEYRING] $DEB_MIRROR $DEB_SUITE $DEB_COMPONENTS"
  echo "deb [signed-by=$DEB_KEYRING] $DEB_MIRROR $DEB_SUITE-updates $DEB_COMPONENTS"
  echo "deb [signed-by=$DEB_KEYRING] $DEB_SECURITY $DEB_SUITE-security $DEB_COMPONENTS"
}
deb_kernel_release() {   # the kernel Debian 13 currently ships, e.g. 6.12.117+deb13-amd64
  debian_keyring
  apt_private "$BUILD_DIR/cache/debian-apt" "$(deb_sources)" update >/dev/null || die "apt update (Debian 13) failed"
  apt-cache -o Dir::Etc::SourceList="$BUILD_DIR/cache/debian-apt/etc/sources.list" -o Dir::Etc::SourceParts=/dev/null \
    -o Dir::State::Lists="$BUILD_DIR/cache/debian-apt/lists" -o Dir::Cache="$BUILD_DIR/cache/debian-apt/cache" \
    -o Dir::State::status=/dev/null -o APT::Architecture=amd64 depends linux-image-amd64 2>/dev/null \
    | sed -n 's/^ *Depends: linux-image-\([0-9].*-amd64\)$/\1/p' | head -1
}
deb_download() {   # deb_download <dest dir> <package...>: verified Debian 13 .debs
  local dest=$1; shift
  debian_keyring
  apt_private "$BUILD_DIR/cache/debian-apt" "$(deb_sources)" update >/dev/null || die "apt update (Debian 13) failed"
  mkdir -p "$dest"
  (cd "$dest" && apt_private "$BUILD_DIR/cache/debian-apt" "$(deb_sources)" download "$@" >/dev/null) || die "download $* failed"
}
