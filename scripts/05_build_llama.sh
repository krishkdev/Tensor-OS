#!/usr/bin/env bash
# Build llama-server (llama.cpp) with CUDA and stage it, plus the CUDA runtime
# libraries it needs, for the rootfs.
#
#   -> $BUILD_DIR/llama-stage/   (merged into the rootfs by 02_build_rootfs.sh)
#        usr/bin/llama-server, usr/bin/llama-bench
#        usr/lib/x86_64-linux-gnu/libllama.so*, libggml.so*, libggml-base.so*
#        usr/lib/tensoros/ggml/libggml-cpu-<variant>.so   (one per CPU generation)
#        usr/lib/tensoros/ggml/libggml-cuda.so            (RTX 20/30/40/50)
#        usr/lib/tensoros/ggml/libggml-vulkan.so          (AMD/Intel GPUs, through Mesa)
#        usr/lib/x86_64-linux-gnu/libcudart.so.*, libcublas*.so.*
#
# Works on the PC you have (Phase 3):
#   * CPU: ggml's backends are loadable libraries (GGML_BACKEND_DL). Every x86
#     CPU variant is built (plain x86-64, SSE4.2, AVX, AVX2, AVX-512, ...) and
#     at startup llama.cpp loads the best one this processor supports, so old
#     CPUs without AVX2 work and new ones use AVX-512.
#   * GPU: the CUDA backend is compiled for every RTX generation the NVIDIA
#     open driver supports. If no GPU works, it's simply not used.
#
# Linked dynamically against glibc and CUDA. libcuda.so itself is NOT staged
# here: it must come from the NVIDIA driver (04_build_nvidia.sh) so it matches
# the kernel module. (Inside WSL, ldd resolves it to Windows' copy in
# /usr/lib/wsl/lib, which must never end up in the image.)
#
# Environment overrides:
#   LLAMA_REF     llama.cpp release tag (default b12332)
#   CUDA_HOME     CUDA toolkit (default /usr/local/cuda)
#   CUDA_ARCHS    GPU architectures (default "75-real;86-real;89-real;120-real":
#                 RTX 20 Turing, 30 Ampere, 40 Ada, 50 Blackwell. Datacenter
#                 Ampere (A100) is 80; it runs the 75 code, slower.)
#   CLEAN=1       rebuild from scratch

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

LLAMA_REF="${LLAMA_REF:-b12332}"
LLAMA_REPO="${LLAMA_REPO:-https://github.com/ggml-org/llama.cpp.git}"
CUDA_HOME="${CUDA_HOME:-/usr/local/cuda}"
CUDA_ARCHS="${CUDA_ARCHS:-75-real;86-real;89-real;120-real}"
SRC="$BUILD_DIR/llama.cpp"
BLD="$SRC/build-cuda"
STAGE="$BUILD_DIR/llama-stage"
LIBDIR_REL="usr/lib/x86_64-linux-gnu"
BACKEND_DIR="/usr/lib/tensoros/ggml"     # where llama-server looks for backends on TensorOS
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

# --- 1b. Vulkan build tools (AMD/Intel GPUs) --------------------------------------------
# The Vulkan backend needs Vulkan headers, SPIR-V headers and the glslc shader
# compiler at build time. They're unpacked from Ubuntu packages into
# $VK (no sudo). At runtime it only needs libvulkan.so.1 + Mesa, from the rootfs.
VK="$BUILD_DIR/vulkan-sdk"
VK_PKGS="glslc libshaderc1 libvulkan-dev spirv-headers"
if [[ ! -x "$VK/usr/bin/glslc" || ! -f "$VK/.pkgs" || "$(cat "$VK/.pkgs")" != "$VK_PKGS" ]]; then
  log "Fetching Vulkan build tools ($VK_PKGS)"
  rm -rf "$VK"; mkdir -p "$VK/debs"
  (cd "$VK/debs" && apt-get download -q $VK_PKGS >/dev/null) || die "apt-get download $VK_PKGS failed"
  for d in "$VK"/debs/*.deb; do dpkg-deb -x "$d" "$VK"; done
  rm -rf "$VK/debs"; echo "$VK_PKGS" > "$VK/.pkgs"
fi
HOST_LIBVULKAN=/usr/lib/x86_64-linux-gnu/libvulkan.so.1
[[ -f "$HOST_LIBVULKAN" ]] || die "libvulkan1 not installed on the build host (sudo apt install libvulkan1)"
SPIRV_CMAKE_DIR="$(dirname "$(find "$VK/usr" -name 'SPIRV-HeadersConfig.cmake' | head -1)")"
[[ -f "$SPIRV_CMAKE_DIR/SPIRV-HeadersConfig.cmake" ]] || die "SPIRV-Headers cmake config not found in $VK"
export LD_LIBRARY_PATH="$VK/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"   # glslc needs libshaderc
"$VK/usr/bin/glslc" --version >/dev/null 2>&1 || die "glslc from $VK doesn't run"

# --- 2. Configure + build ------------------------------------------------------------
# If a previous build was killed mid-way (e.g. WSL shut down), it can leave
# truncated object files that ninja treats as up to date; the link then fails
# with undefined CUDA kernels. A marker detects that case and starts clean.
# A build from before loadable backends (one static binary) is also started clean.
if [[ "${CLEAN:-0}" == 1 || -f "$BLD/.tensoros-build-incomplete" ]] \
   || { [[ -f "$BLD/CMakeCache.txt" ]] && ! grep -q '^GGML_BACKEND_DL:BOOL=ON' "$BLD/CMakeCache.txt"; }; then
  log "Starting a clean build (previous build unfinished, CLEAN=1, or old layout): removing $BLD"
  rm -rf "$BLD"
fi
mkdir -p "$BLD"
touch "$BLD/.tensoros-build-incomplete"

log "Configuring (CUDA archs: $CUDA_ARCHS; Vulkan; all CPU variants, loadable backends)"
cmake -S "$SRC" -B "$BLD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CUDA_COMPILER="$CUDA_HOME/bin/nvcc" \
  -DCMAKE_CUDA_ARCHITECTURES="$CUDA_ARCHS" \
  -DGGML_CUDA=ON \
  -DGGML_VULKAN=ON \
  -DVulkan_INCLUDE_DIR="$VK/usr/include" -DVulkan_LIBRARY="$HOST_LIBVULKAN" \
  -DVulkan_GLSLC_EXECUTABLE="$VK/usr/bin/glslc" -DSPIRV-Headers_DIR="$SPIRV_CMAKE_DIR" \
  -DGGML_NATIVE=OFF \
  -DBUILD_SHARED_LIBS=ON -DGGML_BACKEND_DL=ON -DGGML_CPU_ALL_VARIANTS=ON \
  -DGGML_BACKEND_DIR="$BACKEND_DIR" \
  -DCMAKE_SKIP_BUILD_RPATH=ON \
  -DLLAMA_CURL=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  > "$BUILD_DIR/llama-configure.log" 2>&1 \
  || { tail -n 30 "$BUILD_DIR/llama-configure.log" >&2; die "cmake configure failed (log: $BUILD_DIR/llama-configure.log)"; }

# Backends aren't link dependencies of llama-server any more (they're loaded at
# runtime), so name them explicitly.
mapfile -t BACKENDS < <(ninja -C "$BLD" -t targets all 2>/dev/null | sed -n 's/^\(ggml-cpu-[a-z0-9_]*\|ggml-cuda\|ggml-vulkan\): phony$/\1/p' | sort -u)
[[ " ${BACKENDS[*]} " == *" ggml-cuda "* ]] || die "ggml-cuda target not found"
[[ " ${BACKENDS[*]} " == *" ggml-vulkan "* ]] || die "ggml-vulkan target not found"
(( ${#BACKENDS[@]} >= 5 )) || die "expected several ggml-cpu-* variant targets, found: ${BACKENDS[*]}"
log "Building ${TARGETS[*]} + ${#BACKENDS[@]} backends with $JOBS jobs (CUDA kernels for 4 GPU generations take a long time)"
cmake --build "$BLD" --target "${TARGETS[@]}" "${BACKENDS[@]}" -j "$JOBS" > "$BUILD_DIR/llama-build.log" 2>&1 \
  || { tail -n 30 "$BUILD_DIR/llama-build.log" >&2; die "build failed (log: $BUILD_DIR/llama-build.log)"; }
rm -f "$BLD/.tensoros-build-incomplete"

# --- 3. Stage binaries, libraries, backends, CUDA runtime (recreated every run) -----------
log "Staging into $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/usr/bin" "$STAGE/$LIBDIR_REL" "$STAGE$BACKEND_DIR"
for t in "${TARGETS[@]}"; do
  install -m 0755 "$BLD/bin/$t" "$STAGE/usr/bin/$t"
  strip --strip-unneeded "$STAGE/usr/bin/$t"
done
# Core libraries (with their soname symlinks) go in the standard library path.
for pat in 'libllama.so*' 'libggml.so*' 'libggml-base.so*' 'libmtmd.so*'; do
  find "$BLD/bin" -maxdepth 1 -name "$pat" -exec cp -a {} "$STAGE/$LIBDIR_REL/" \;
done
[[ -e "$STAGE/$LIBDIR_REL/libllama.so" || -n "$(find "$STAGE/$LIBDIR_REL" -name 'libllama.so*')" ]] || die "libllama.so not found in $BLD/bin"
for b in "${BACKENDS[@]}"; do
  install -m 0644 "$BLD/bin/lib$b.so" "$STAGE$BACKEND_DIR/lib$b.so"
done
find "$STAGE/$LIBDIR_REL" "$STAGE$BACKEND_DIR" -type f -name '*.so*' -exec strip --strip-unneeded {} +

# Libraries the rootfs gets from Ubuntu packages (configs/rootfs-packages.txt).
is_base_lib() {
  case "$1" in
    libc.so*|libm.so*|libdl.so*|libpthread.so*|librt.so*|libresolv.so*|ld-linux*|libgcc_s.so*|libstdc++.so*|libgomp.so*|libssl.so*|libcrypto.so*) return 0 ;;
    libllama.so*|libggml*.so*|libmtmd.so*) return 0 ;;   # staged above
    libvulkan.so*) return 0 ;;   # Vulkan loader: Ubuntu's libvulkan1 in the rootfs, next to Mesa
  esac
  return 1
}
for f in "$BLD/bin/llama-server" "$BLD/bin/llama-bench" "$STAGE$BACKEND_DIR"/*.so; do
  while read -r name path; do
    [[ "$name" == libcuda.so* ]] && continue      # from the NVIDIA driver, never from here
    is_base_lib "$name" && continue
    [[ "$path" == "not" ]] && die "$(basename "$f") needs $name, which was not found on the build host"
    [[ -e "$STAGE/$LIBDIR_REL/$name" ]] || cp -L "$path" "$STAGE/$LIBDIR_REL/$name"
  done < <(LD_LIBRARY_PATH="$BLD/bin:$CUDA_HOME/lib64" ldd "$f" | awk '/=>/ {print $1, $3}')
done

# Licenses. CUDA's EULA lets these runtime libraries be redistributed (its
# Attachment A) only unmodified: they're copied after the strip step above,
# and checked against the toolkit's files below.
install -D -m 0644 "$CUDA_HOME/EULA.txt" "$STAGE/usr/share/doc/cuda/EULA.txt"
install -D -m 0644 "$SRC/LICENSE" "$STAGE/usr/share/doc/llama.cpp/LICENSE"
for f in "$STAGE/$LIBDIR_REL"/libcu*.so*; do
  [[ -f "$f" && ! -L "$f" ]] || continue
  src=$(find -L "$CUDA_HOME/lib64" "$CUDA_HOME/targets" -name "$(basename "$f")" -type f 2>/dev/null | head -1)
  [[ -n "$src" ]] && cmp -s "$f" "$src" || die "$(basename "$f") differs from the CUDA toolkit's copy (the EULA allows redistributing it only unmodified)"
done

# --- 4. Sanity -----------------------------------------------------------------------
LD_LIBRARY_PATH="$BLD/bin" "$BLD/bin/llama-server" --version 2>&1 | grep -qi 'version' || die "llama-server --version failed"
if [[ -n "$(find "$STAGE" -name 'libcuda.so*')" ]]; then die "libcuda leaked into the llama stage"; fi
for v in x64 sse42 haswell; do
  [[ -f "$STAGE$BACKEND_DIR/libggml-cpu-$v.so" ]] || die "CPU variant $v missing (needed for older/common CPUs)"
done
# Every requested GPU architecture must really be in the CUDA backend.
if command -v "$CUDA_HOME/bin/cuobjdump" >/dev/null; then
  archs=$("$CUDA_HOME/bin/cuobjdump" --list-elf "$STAGE$BACKEND_DIR/libggml-cuda.so" 2>/dev/null | grep -o 'sm_[0-9]*' | sort -u | tr '\n' ' ')
  for a in $(echo "$CUDA_ARCHS" | tr ';' '\n' | sed 's/-.*//'); do
    [[ " $archs " == *" sm_$a "* ]] || die "libggml-cuda.so has no code for sm_$a (found: $archs)"
  done
  log "CUDA code for: $archs"
fi

log "Done: llama.cpp $LLAMA_REF, staged $(du -sh "$STAGE" | cut -f1)"
(cd "$STAGE" && du -h usr/bin/* "$LIBDIR_REL"/* "${BACKEND_DIR#/}"/* | sort -h | tail -12)
