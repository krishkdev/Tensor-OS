#!/usr/bin/env bash
# Phase 2: build llama-server (llama.cpp) with CUDA and stage it, plus the
# CUDA runtime libraries it links against, for the rootfs.
#
#   -> $BUILD_DIR/llama-stage/   (merged into the rootfs by 02_build_rootfs.sh)
#        usr/bin/llama-server, usr/bin/llama-bench
#        usr/lib/x86_64-linux-gnu/libcudart.so.*, libcublas*.so.*, ...
#
# Linked dynamically against glibc and CUDA. libcuda.so itself is NOT staged
# here: it must come from the NVIDIA driver (04_build_nvidia.sh) so it matches
# the kernel module. (Inside WSL, ldd resolves it to Windows' copy in
# /usr/lib/wsl/lib, which must never end up in the image.)
#
# Environment overrides:
#   LLAMA_REF     llama.cpp release tag (default b12332)
#   CUDA_HOME     CUDA toolkit (default /usr/local/cuda)
#   CUDA_ARCHS    GPU architectures to compile for (default 120 = RTX 50-series;
#                 e.g. "75;86;89;120" for RTX 20/30/40/50)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

LLAMA_REF="${LLAMA_REF:-b12332}"
LLAMA_REPO="${LLAMA_REPO:-https://github.com/ggml-org/llama.cpp.git}"
CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
CUDA_ARCHS="${CUDA_ARCHS:-120}"
SRC="$BUILD_DIR/llama.cpp"
BLD="$SRC/build-cuda"
STAGE="$BUILD_DIR/llama-stage"
LIBDIR_REL="usr/lib/x86_64-linux-gnu"
TARGETS=(llama-server llama-bench)

[[ -x "$CUDA_HOME/bin/nvcc" ]] || die "nvcc not found in $CUDA_HOME/bin. Install the CUDA toolkit (see CLAUDE.md)."
command -v cmake >/dev/null && command -v ninja >/dev/null || die "cmake and ninja are required (apt install cmake ninja-build)"

# --- 1. Source at the pinned release -----------------------------------------------
if [[ ! -d "$SRC/.git" ]]; then
  log "Cloning llama.cpp $LLAMA_REF"
  git clone --depth 1 --branch "$LLAMA_REF" "$LLAMA_REPO" "$SRC"
elif [[ "$(git -C "$SRC" describe --tags --exact-match 2>/dev/null)" != "$LLAMA_REF" ]]; then
  log "Switching llama.cpp to $LLAMA_REF"
  git -C "$SRC" fetch --depth 1 origin tag "$LLAMA_REF"
  git -C "$SRC" checkout -q "$LLAMA_REF"
else
  log "llama.cpp already at $LLAMA_REF"
fi

# --- 2. Configure + build ------------------------------------------------------------
# If a previous build was killed mid-way (e.g. WSL shut down), it can leave
# truncated object files that ninja treats as up to date; the link then fails
# with undefined CUDA kernels. A marker detects that case and starts clean.
if [[ "${CLEAN:-0}" == 1 || -f "$BLD/.tensoros-build-incomplete" ]]; then
  log "Previous build did not finish (or CLEAN=1): removing $BLD"
  rm -rf "$BLD"
fi
mkdir -p "$BLD"
touch "$BLD/.tensoros-build-incomplete"

# CPU flags: x86-64-v3 baseline (AVX2/FMA/F16C), not tuned to the build machine,
# so the binary runs on other PCs too.
log "Configuring (CUDA archs: $CUDA_ARCHS)"
cmake -S "$SRC" -B "$BLD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CUDA_COMPILER="$CUDA_HOME/bin/nvcc" \
  -DCMAKE_CUDA_ARCHITECTURES="$CUDA_ARCHS" \
  -DGGML_CUDA=ON \
  -DGGML_NATIVE=OFF -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON \
  -DBUILD_SHARED_LIBS=OFF \
  -DLLAMA_CURL=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  > "$BUILD_DIR/llama-configure.log" 2>&1 \
  || { tail -n 30 "$BUILD_DIR/llama-configure.log" >&2; die "cmake configure failed (log: $BUILD_DIR/llama-configure.log)"; }

log "Building ${TARGETS[*]} with $JOBS jobs (CUDA kernels take a while)"
cmake --build "$BLD" --target "${TARGETS[@]}" -j "$JOBS" > "$BUILD_DIR/llama-build.log" 2>&1 \
  || { tail -n 30 "$BUILD_DIR/llama-build.log" >&2; die "build failed (log: $BUILD_DIR/llama-build.log)"; }
rm -f "$BLD/.tensoros-build-incomplete"

# --- 3. Stage binaries + CUDA runtime libraries (recreated every run) ----------------------
log "Staging into $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/usr/bin" "$STAGE/$LIBDIR_REL"
for t in "${TARGETS[@]}"; do
  install -m 0755 "$BLD/bin/$t" "$STAGE/usr/bin/$t"
  strip --strip-unneeded "$STAGE/usr/bin/$t"
done

# Libraries the rootfs already has from the glibc runtime (02_build_rootfs.sh).
is_base_lib() {
  case "$1" in
    libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|ld-linux*|libgcc_s.so*|libstdc++.so*) return 0 ;;
  esac
  return 1
}

for t in "${TARGETS[@]}"; do
  while read -r name path; do
    [[ "$name" == libcuda.so* ]] && continue      # from the NVIDIA driver, never from here
    is_base_lib "$name" && continue
    [[ "$path" == "not" ]] && die "$t needs $name, which was not found on the build host"
    [[ -e "$STAGE/$LIBDIR_REL/$name" ]] || cp -L "$path" "$STAGE/$LIBDIR_REL/$name"
  done < <(LD_LIBRARY_PATH="$CUDA_HOME/lib64" ldd "$BLD/bin/$t" | awk '/=>/ {print $1, $3}')
done

# --- 4. Sanity -----------------------------------------------------------------------
"$BLD/bin/llama-server" --version 2>&1 | grep -qi 'version' || die "llama-server --version failed"
if [[ -n "$(find "$STAGE" -name 'libcuda.so*')" ]]; then die "libcuda leaked into the llama stage"; fi

log "Done: llama.cpp $LLAMA_REF, staged $(du -sh "$STAGE" | cut -f1)"
(cd "$STAGE" && du -h usr/bin/* "$LIBDIR_REL"/* | sort -h)
