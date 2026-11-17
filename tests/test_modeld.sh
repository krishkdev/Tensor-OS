#!/usr/bin/env bash
# Unit tests for tensor-modeld (config parsing, validation, API key handling).
# Runs it twice per case, under two different minimal tool sets, so it doesn't
# depend on one implementation's quirks:
#   - BusyBox ash + applets (the static BusyBox from 02b_build_initramfs.sh)
#   - the build host's dash + GNU tools (same as the Ubuntu-based rootfs)
#
#   bash tests/test_modeld.sh

set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$HOME/tensoros-build}"
BB_BIN="$BUILD_DIR/busybox-static"
[[ -x "$BB_BIN" ]] || { echo "Build BusyBox first (scripts/02b_build_initramfs.sh)"; exit 1; }

MODELD="$REPO/rootfs_overlay/usr/lib/tensoros/tensor-modeld"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bb"
"$BB_BIN" --install -s "$T/bb"

# FLAVOR selects the tool set for run_modeld; the whole suite runs once per flavor.
FLAVOR="${FLAVOR:-busybox}"
if [[ -z "${_TEST_MODELD_CHILD:-}" ]]; then
  rc=0
  for f in busybox gnu; do
    echo "=== tool set: $f"
    FLAVOR=$f _TEST_MODELD_CHILD=1 bash "${BASH_SOURCE[0]}" || rc=1
  done
  exit $rc
fi
case "$FLAVOR" in
  busybox) SHELL_CMD=("$T/bb/sh");   TOOL_PATH="$T/bb" ;;
  gnu)     SHELL_CMD=(/bin/dash);    TOOL_PATH="/usr/bin:/bin:/usr/sbin:/sbin" ;;
esac
pass=0; fail=0

# run_modeld <conf-content|@none>  -> sets RC, OUT; data dir has a valid model
run_modeld() {
  rm -rf "$T/data" "$T/run"; mkdir -p "$T/data/models" "$T/run"
  printf 'GGUF\x03\x00\x00\x00fake-model' > "$T/data/models/good.gguf"
  printf 'NOPEnotgguf' > "$T/data/models/bad.gguf"
  : > "$T/data/models/empty.gguf"
  [[ "$1" != "@none" ]] && printf '%b' "$1" > "$T/data/tensoros.conf"
  OUT=$(env -i PATH="$TOOL_PATH" \
        TENSOROS_TEST=1 TENSOR_DATA_DIR="$T/data" TENSOROS_RUN_DIR="$T/run" \
        TENSOROS_DEFAULT_CONF="$REPO/rootfs_overlay/usr/share/tensoros/tensoros.conf.default" \
        "${SHELL_CMD[@]}" "$MODELD" 2>&1)
  RC=$?
}
ok()   { echo "  PASS  $1"; pass=$((pass + 1)); }
bad()  { echo "  FAIL  $1"; echo "        rc=$RC out: $OUT"; fail=$((fail + 1)); }
expect_ok()   { run_modeld "$2"; [[ $RC == 0 && -f "$T/run/config.ok" ]] && ok "$1" || bad "$1"; }
expect_err()  { run_modeld "$2"; [[ $RC != 0 && ! -f "$T/run/config.ok" ]] && grep -q -- "$3" "$T/run/error" && ok "$1" || bad "$1 (want error matching '$3')"; }

echo "tensor-modeld tests"

# --- Valid configs ---
expect_ok "minimal config" 'MODEL=models/good.gguf\n'
grep -q "^HOST='0.0.0.0'$" "$T/run/runtime.env" && grep -q "^GPU_LAYERS='auto'$" "$T/run/runtime.env" \
  && ok "defaults: LAN on, GPU_LAYERS auto" || bad "defaults"
expect_ok "Windows CRLF line endings" 'MODEL=models/good.gguf\r\nPORT=9000\r\n'
grep -q "^PORT='9000'$" "$T/run/runtime.env" && ok "CRLF value parsed cleanly" || bad "CRLF value"
expect_ok "comments, blanks, spaces, quotes" '# hi\n\n  MODEL = "models/good.gguf"  \nALLOW_LAN=false\n'
grep -q "^HOST='127.0.0.1'$" "$T/run/runtime.env" && ok "ALLOW_LAN=false binds localhost" || bad "ALLOW_LAN=false"
expect_ok "no trailing newline" 'MODEL=models/good.gguf'
expect_ok "GPU_LAYERS number" 'MODEL=models/good.gguf\nGPU_LAYERS=20\n'
grep -q "^GPU_LAYERS='20'$" "$T/run/runtime.env" && ok "GPU_LAYERS number passed through" || bad "GPU_LAYERS number"
expect_ok "GPU_LAYERS all" 'MODEL=models/good.gguf\nGPU_LAYERS=all\n'
grep -q "^GPU_LAYERS='all'$" "$T/run/runtime.env" && ok "GPU_LAYERS all passed through" || bad "GPU_LAYERS all"
expect_ok "GPU_LAYERS auto" 'MODEL=models/good.gguf\nGPU_LAYERS=auto\n'
expect_err "GPU_LAYERS too big" 'MODEL=models/good.gguf\nGPU_LAYERS=1000\n' 'GPU_LAYERS must be'

# --- API key ---
run_modeld 'MODEL=models/good.gguf\n'
k1=$(cat "$T/run/api_key" 2>/dev/null)
[[ "$k1" =~ ^[0-9a-f]{64}$ && -f "$T/run/api_key_new" && -f "$T/data/.tensoros/api_key" ]] \
  && ok "generates 64-hex key, saves it, marks it new" || bad "key generation"
# Second boot with same data dir: key must persist and not be "new".
OUT=$(env -i PATH="$TOOL_PATH" TENSOROS_TEST=1 \
      TENSOR_DATA_DIR="$T/data" TENSOROS_RUN_DIR="$T/run" "${SHELL_CMD[@]}" "$MODELD" 2>&1); RC=$?
k2=$(cat "$T/run/api_key" 2>/dev/null)
[[ $RC == 0 && "$k1" == "$k2" && ! -f "$T/run/api_key_new" ]] && ok "key persists across reboots" || bad "key persistence"
[[ "$(stat -c %a "$T/run/api_key")" == 600 ]] && ok "runtime key file is mode 600" || bad "key file mode"
expect_ok "user-set API_KEY" 'MODEL=models/good.gguf\nAPI_KEY=my-own-key_1234567890\n'
[[ "$(cat "$T/run/api_key")" == "my-own-key_1234567890" ]] && ok "user key used as-is" || bad "user key"
expect_err "API_KEY too short" 'MODEL=models/good.gguf\nAPI_KEY=short\n' 'API_KEY must be'
expect_err "API_KEY with bad chars" 'MODEL=models/good.gguf\nAPI_KEY=abc def ghi jkl mno pqr\n' 'API_KEY must be'

# --- Missing / invalid ---
expect_err "no config file -> template created" '@none' 'template was created'
[[ -f "$T/data/tensoros.conf" ]] && ok "template written to data partition" || bad "template file"
expect_err "MODEL empty" 'MODEL=\n' 'MODEL is not set'
expect_err "model file missing" 'MODEL=models/nope.gguf\n' 'not found'
expect_err "not a GGUF file" 'MODEL=models/bad.gguf\n' 'Not a GGUF'
expect_err "empty model file" 'MODEL=models/empty.gguf\n' 'empty'
expect_err "path traversal" 'MODEL=models/../../etc/passwd.gguf\n' "no '..'"
expect_err "absolute path" 'MODEL=/etc/x.gguf\n' 'must look like'
expect_err "space in filename" 'MODEL=models/my model.gguf\n' 'must look like'
expect_err "unknown setting" 'MODEL=models/good.gguf\nFOO=1\n' 'unknown setting'
expect_err "duplicate setting" 'MODEL=models/good.gguf\nPORT=1\nPORT=2\n' 'more than once'
expect_err "line without =" 'MODEL=models/good.gguf\njunk\n' 'expected SETTING=value'
expect_err "PORT not numeric" 'MODEL=models/good.gguf\nPORT=80a\n' 'PORT must be'
expect_err "PORT out of range" 'MODEL=models/good.gguf\nPORT=70000\n' 'PORT must be'
expect_err "PORT zero" 'MODEL=models/good.gguf\nPORT=0\n' 'PORT must be'
expect_err "CONTEXT too small" 'MODEL=models/good.gguf\nCONTEXT=10\n' 'CONTEXT must be'
expect_err "GPU_LAYERS invalid" 'MODEL=models/good.gguf\nGPU_LAYERS=most\n' 'GPU_LAYERS must be'
expect_err "ALLOW_LAN invalid" 'MODEL=models/good.gguf\nALLOW_LAN=yes\n' 'ALLOW_LAN must be'

# --- Injection attempts must not execute anything ---
rm -f /tmp/tensoros-pwned
expect_err "command substitution in value" 'MODEL=models/good.gguf\nPORT=$(touch /tmp/tensoros-pwned)\n' 'PORT must be'
expect_err "backticks in value" 'MODEL=models/good.gguf\nCONTEXT=`touch /tmp/tensoros-pwned`\n' 'CONTEXT must be'
expect_err "semicolon in key" 'MODEL=models/good.gguf\nPORT;touch /tmp/tensoros-pwned=1\n' 'unknown setting'
run_modeld 'MODEL=models/good.gguf\nAPI_KEY=$(touch${IFS}/tmp/tensoros-pwned)\n'
[[ ! -e /tmp/tensoros-pwned ]] && ok "no injected command ever ran" || { bad "INJECTION EXECUTED"; rm -f /tmp/tensoros-pwned; }

# --- Wi-Fi ---
expect_ok "Wi-Fi WPA2/3" 'MODEL=models/good.gguf\nWIFI_SSID=My Home "5G"\nWIFI_PASSWORD=pa ss"wo#rd\\x\nWIFI_COUNTRY=in\n'
W="$T/run/wifi.conf"
# "My Home "5G"" in hex:
grep -qx '  ssid=4d7920486f6d652022354722' "$W" && ok "SSID written as hex (quotes can't break the file)" || bad "SSID hex ($(grep ssid= "$W"))"
grep -qxF '  psk="pa ss"wo#rd\x"' "$W" && grep -qx 'country=IN' "$W" && grep -q 'SAE' "$W" && ok "password, country (uppercased), WPA3" || bad "wifi.conf contents: $(cat "$W")"
[[ "$(stat -c %a "$W")" == 600 ]] && ok "wifi.conf is mode 600" || bad "wifi.conf mode"
[[ "$(cat "$T/run/wifi_ssid")" == 'My Home "5G"' ]] && ok "SSID kept for display" || bad "wifi_ssid"
expect_ok "Wi-Fi open network" 'MODEL=models/good.gguf\nWIFI_SSID=CafeFree\n'
grep -qx '  key_mgmt=NONE' "$T/run/wifi.conf" && ! grep -q psk "$T/run/wifi.conf" && ok "open network: no key" || bad "open network"
expect_ok "no Wi-Fi configured" 'MODEL=models/good.gguf\nWIFI_SSID=\n'
[[ ! -f "$T/run/wifi.conf" ]] && ok "no wifi.conf without WIFI_SSID" || bad "unexpected wifi.conf"
expect_err "Wi-Fi password too short" 'MODEL=models/good.gguf\nWIFI_SSID=Home\nWIFI_PASSWORD=short\n' 'WIFI_PASSWORD must be'
expect_err "Wi-Fi password without SSID" 'MODEL=models/good.gguf\nWIFI_PASSWORD=longenough123\n' 'WIFI_SSID'
expect_err "Wi-Fi SSID too long" 'MODEL=models/good.gguf\nWIFI_SSID=123456789012345678901234567890123\n' 'too long'
expect_err "Wi-Fi bad country" 'MODEL=models/good.gguf\nWIFI_SSID=Home\nWIFI_COUNTRY=USA\n' 'WIFI_COUNTRY'
# A fresh drive without a model must still get online over Wi-Fi.
expect_err "Wi-Fi set, model missing" 'MODEL=\nWIFI_SSID=Home\nWIFI_PASSWORD=longenough123\n' 'MODEL is not set'
[[ -f "$T/run/wifi.conf" ]] && ok "Wi-Fi config written even when the model is missing" || bad "no wifi.conf when model missing"
rm -f /tmp/tensoros-pwned
run_modeld 'MODEL=models/good.gguf\nWIFI_SSID=$(touch /tmp/tensoros-pwned)\nWIFI_PASSWORD=`touch /tmp/tensoros-pwned`x\n'
[[ ! -e /tmp/tensoros-pwned ]] && ok "no injection through Wi-Fi values" || { bad "INJECTION via Wi-Fi"; rm -f /tmp/tensoros-pwned; }

# --- tensor-compute: GPU or CPU ---
COMPUTE_SH="$REPO/rootfs_overlay/usr/lib/tensoros/tensor-compute"
# run_compute <GPU_LAYERS> <nvidia: yes|no> [force_cpu] [integrated] [vktest] [vk:<type>:<name>]...
#   -> sets RC, OUT, NGL, DEVICE, VK_VISIBLE, COMPUTE
run_compute() {
  local layers=$1 nv=$2 a idx=0; shift 2
  rm -rf "$T/run" "$T/gpus"; mkdir -p "$T/run" "$T/gpus"
  printf "GPU_LAYERS='%s'\nGPU_INTEGRATED='false'\n" "$layers" > "$T/run/runtime.env"
  if [[ "$nv" == yes ]]; then touch "$T/gpus/0000:01:00.0"; echo "NVIDIA GeForce RTX 5050, 8151 MiB" > "$T/run/gpu_status"
  else echo "no NVIDIA GPU found" > "$T/run/gpu_status"; fi
  for a in "$@"; do
    case "$a" in
      force_cpu)  touch "$T/run/force_cpu" ;;
      integrated) sed -i "s/^GPU_INTEGRATED=.*/GPU_INTEGRATED='true'/" "$T/run/runtime.env" ;;
      vktest)     touch "$T/run/vulkantest" ;;
      vk:*)       a=${a#vk:}; echo "$idx|${a%%:*}|0x1002|${a#*:}" >> "$T/run/vulkan_devices"; idx=$((idx + 1)) ;;
    esac
  done
  OUT=$(env -i PATH="$TOOL_PATH" TENSOROS_RUN_DIR="$T/run" TENSOROS_NVIDIA_GPUS="$T/gpus" "${SHELL_CMD[@]}" "$COMPUTE_SH" 2>&1); RC=$?
  NGL=""; DEVICE=""; VK_VISIBLE=""; COMPUTE=""
  [[ -f "$T/run/compute.env" ]] && eval "$(cat "$T/run/compute.env")"
}
run_compute auto no;  [[ $RC == 0 && $NGL == 0 && $DEVICE == none && $COMPUTE == "CPU, because no GPU is usable: no supported GPU found" ]] && ok "auto without GPU -> CPU (--device none), says why" || bad "auto/no GPU ($NGL | $DEVICE | $COMPUTE)"
run_compute auto yes; [[ $RC == 0 && $NGL == auto && -z $DEVICE && -z $VK_VISIBLE && $COMPUTE == "GPU: NVIDIA GeForce RTX 5050"* ]] && ok "auto with GPU -> GPU (llama.cpp fits layers)" || bad "auto/GPU ($NGL | $COMPUTE)"
run_compute all no;   [[ $RC == 1 && $OUT == *"GPU_LAYERS=auto"* && ! -f "$T/run/compute.env" ]] && ok "all without GPU -> refuses, suggests auto" || bad "all/no GPU"
run_compute all yes;  [[ $RC == 0 && $NGL == all ]] && ok "all with GPU -> all layers" || bad "all/GPU ($NGL)"
run_compute 20 no;    [[ $RC == 1 ]] && ok "N>0 without GPU -> refuses" || bad "20/no GPU"
run_compute 20 yes;   [[ $RC == 0 && $NGL == 20 ]] && ok "N with GPU -> N layers" || bad "20/GPU ($NGL)"
run_compute 0 yes;    [[ $RC == 0 && $NGL == 0 && $DEVICE == none && $COMPUTE == CPU* ]] && ok "0 -> CPU even with a GPU" || bad "0/GPU ($NGL)"
run_compute all yes force_cpu; [[ $RC == 0 && $NGL == 0 && $DEVICE == none && $COMPUTE == "CPU (chosen in the boot menu)" ]] && ok "boot menu CPU only wins over all" || bad "force_cpu ($NGL)"
# AMD/Intel through Vulkan
run_compute auto no "vk:discrete_gpu:AMD Radeon RX 7600 (RADV NAVI33)"
[[ $RC == 0 && $NGL == auto && $VK_VISIBLE == 0 && $COMPUTE == "GPU: AMD Radeon RX 7600 (RADV NAVI33) (Vulkan)" ]] && ok "AMD graphics card -> Vulkan" || bad "discrete vk ($VK_VISIBLE | $COMPUTE)"
run_compute auto no "vk:integrated_gpu:AMD Radeon 760M (RADV PHOENIX)" "vk:discrete_gpu:Intel Arc A770 (DG2)"
[[ $VK_VISIBLE == 1 && $COMPUTE == *"Arc A770"* ]] && ok "graphics card preferred over integrated GPU" || bad "discrete over integrated ($VK_VISIBLE | $COMPUTE)"
run_compute auto no "vk:integrated_gpu:AMD Radeon 760M (RADV PHOENIX)"
[[ $NGL == 0 && $DEVICE == none && $COMPUTE == *"integrated GPU AMD Radeon 760M (RADV PHOENIX) not used (GPU_INTEGRATED=true"* ]] && ok "integrated GPU not used by default, says how to enable" || bad "integrated default ($COMPUTE)"
run_compute auto no integrated "vk:integrated_gpu:AMD Radeon 760M (RADV PHOENIX)"
[[ $NGL == auto && $VK_VISIBLE == 0 && $COMPUTE == *"integrated, Vulkan"* ]] && ok "GPU_INTEGRATED=true -> integrated GPU" || bad "integrated on ($VK_VISIBLE | $COMPUTE)"
run_compute all no "vk:integrated_gpu:Intel Graphics (ADL GT2)"
[[ $RC == 1 && $OUT == *"GPU_INTEGRATED=true"* ]] && ok "all + only an integrated GPU -> refuses, mentions GPU_INTEGRATED" || bad "all/integrated ($OUT)"
run_compute auto yes integrated "vk:integrated_gpu:AMD Radeon 760M (RADV PHOENIX)"
[[ $NGL == auto && -z $VK_VISIBLE && $COMPUTE == "GPU: NVIDIA"* ]] && ok "NVIDIA + integrated GPU -> NVIDIA only, never split" || bad "nvidia+igpu ($VK_VISIBLE | $COMPUTE)"
run_compute auto no "vk:cpu:llvmpipe (LLVM 20.1.2, 256 bits)"
[[ $NGL == 0 && $DEVICE == none ]] && ok "software Vulkan ignored outside the self-test" || bad "lavapipe used ($COMPUTE)"
run_compute auto no vktest "vk:cpu:llvmpipe (LLVM 20.1.2, 256 bits)"
[[ $NGL == auto && $VK_VISIBLE == 0 ]] && ok "self-test: software Vulkan stands in for a GPU" || bad "vulkantest ($COMPUTE)"
run_modeld 'MODEL=models/good.gguf\nGPU_INTEGRATED=true\n'; grep -q "^GPU_INTEGRATED='true'$" "$T/run/runtime.env" && ok "GPU_INTEGRATED=true passed through" || bad "GPU_INTEGRATED in runtime.env"
expect_err "GPU_INTEGRATED invalid" 'MODEL=models/good.gguf\nGPU_INTEGRATED=yes\n' 'GPU_INTEGRATED must be'

echo
echo "$pass passed, $fail failed"
[[ $fail == 0 ]]
