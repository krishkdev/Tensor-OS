#!/bin/bash
set -eu
bench="$(dirname "$0")/../rootfs_overlay/usr/lib/tensoros/tensor-bench"
# Exercise only argument parsing. Stop before any mounts or service operations.
fixture=$(mktemp)
trap 'rm -f "$fixture"' EXIT
sed -e '/^\. .*tensor-svc/d' -e '/^die()/,$d' "$bench" > "$fixture"
echo 'echo "$REQUESTS $REPS $ENVIRONMENT"' >> "$fixture"
for bad in '--requests' '--requests 0' '--reps -1' '--reps 2x' '--requests 00'; do
  rc=0
  sh "$fixture" $bad 2>/dev/null || rc=$?
  test "$rc" = 2
done
test "$(TENSOR_BENCH_ENV=vm sh "$fixture" --requests 3 --reps 4)" = "3 4 vm"
test "$(TENSOR_BENCH_ENV=physical sh "$fixture" --quick)" = "2 1 physical"

# --- tensor-envdetect: VM / physical / unknown -------------------------------------
detect="$(dirname "$0")/../rootfs_overlay/usr/lib/tensoros/tensor-envdetect"
E=$(mktemp -d)
trap 'rm -f "$fixture"; rm -rf "$E"' EXIT
mkdir -p "$E/dmi-real" "$E/dmi-qemu" "$E/dmi-none"
echo "Acer" > "$E/dmi-real/sys_vendor"; echo "Nitro ANV16-42" > "$E/dmi-real/product_name"
echo "QEMU" > "$E/dmi-qemu/sys_vendor"; echo "Standard PC (Q35 + ICH9, 2009)" > "$E/dmi-qemu/product_name"
printf 'processor\t: 0\nflags\t\t: fpu sse2 avx2 hypervisor\n' > "$E/cpu-vm"
printf 'processor\t: 0\nflags\t\t: fpu sse2 avx2\n' > "$E/cpu-hw"
det() { TENSOROS_DETECT_VIRT= TENSOROS_CPUINFO="$E/$1" TENSOROS_DMI_DIR="$E/$2" sh "$detect" | cut -d' ' -f1; }
test "$(det cpu-vm dmi-real)" = vm
test "$(det cpu-hw dmi-qemu)" = vm
test "$(det cpu-hw dmi-real)" = physical
test "$(det cpu-hw dmi-none)" = unknown
test "$(det missing dmi-real)" = unknown
printf '#!/bin/sh\necho kvm\n' > "$E/detect-virt"; chmod +x "$E/detect-virt"
test "$(TENSOROS_DETECT_VIRT="$E/detect-virt" TENSOROS_CPUINFO="$E/cpu-hw" TENSOROS_DMI_DIR="$E/dmi-real" sh "$detect")" = "vm systemd-detect-virt=kvm"
echo "tensor-envdetect: 6 cases passed"

# --- Whole benchmark with stubbed tools (needs jq, like the OS image) ---------------------
if ! command -v jq >/dev/null; then echo "SKIP end-to-end tensor bench tests: jq not found"; exit 0; fi
mkdir -p "$E/bin" "$E/lib"
cp "$detect" "$E/lib/tensor-envdetect"
cat > "$E/lib/tensor-svc" <<STUB
svc_start() { echo start >> "$E/svc.log"; }
svc_stop()  { echo stop >> "$E/svc.log"; }
STUB
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$E/bin/$1"; chmod +x "$E/bin/$1"; }
stub mountpoint 'exit 0'
stub sleep 'exit 0'
stub pidof 'exit 1'
stub nvidia-smi 'exit 9'
stub free 'echo "               total        used        free      shared  buff/cache   available"; echo "Mem:            7590         610        5847           3        1283        6979"'
stub curl 'for a; do case "$a" in */health) printf 200; exit 0 ;; esac; done
printf "%s\n%s" "{\"timings\":{\"prompt_n\":12,\"prompt_ms\":30.5,\"predicted_n\":8,\"predicted_per_second\":42.0}}" 0.250'
stub llama-bench 'case "$LB_MODE" in
  interrupt) kill -TERM $PPID; exit 1 ;;
  fail) echo "model failed to load" >&2; exit 3 ;;
esac
echo "[{\"n_prompt\":16,\"n_gen\":0,\"avg_ts\":101.5,\"stddev_ts\":1.5,\"backends\":\"CPU\",\"n_gpu_layers\":0},{\"n_prompt\":0,\"n_gen\":4,\"avg_ts\":20.25,\"stddev_ts\":0.5,\"backends\":\"CPU\",\"n_gpu_layers\":0}]"'
bench_run() {   # bench_run <declared env|""> <cpuinfo fixture> [LB_MODE] -> RC, OUTPUT, JSON
  rm -rf "$E/run" "$E/data" "$E/svc.log"; mkdir -p "$E/run" "$E/data/models"
  printf 'GGUF0123456789' > "$E/data/models/m.gguf"
  printf "PORT='8080'\nMODEL_NAME='m'\nMODEL_PATH='%s'\nCONTEXT='4096'\nGPU_LAYERS='auto'\n" "$E/data/models/m.gguf" > "$E/run/runtime.env"
  printf "NGL='0'\nDEVICE='none'\nVK_VISIBLE=''\nCOMPUTE='CPU'\n" > "$E/run/compute.env"
  echo testkey > "$E/run/api_key"; echo CPU > "$E/run/compute"; echo "no NVIDIA GPU found" > "$E/run/gpu_status"
  echo "CPU | layers on GPU 0 | CPU variant zen4" > "$E/run/compute.actual"
  printf 'tensor_boot_start 1.25\napi_ready 20.5\n' > "$E/run/boot_times"
  RC=0
  OUTPUT=$(env PATH="$E/bin:$PATH" TENSOROS_TEST=1 TENSOROS_RUN_DIR="$E/run" TENSOR_DATA_DIR="$E/data" TENSOROS_LIB_DIR="$E/lib" \
           TENSOR_BENCH_ENV="$1" TENSOROS_DETECT_VIRT= TENSOROS_CPUINFO="$E/$2" TENSOROS_DMI_DIR="$E/dmi-real" LB_MODE="${3:-}" \
           sh "$bench" --quick 2>&1) || RC=$?
  JSON=$(ls "$E"/data/.tensoros/bench/*.json 2>/dev/null | head -1)
}
q() { jq -r "$1" "$JSON"; }

bench_run vm cpu-vm
test "$RC" = 0
grep -q '^Environment: declared vm; detected vm (cpu-flag=hypervisor)' "$E"/data/.tensoros/bench/*.md
test "$(tr '\n' ' ' < "$E/svc.log")" = "stop start "
test "$(q '.schema + " " + (.complete|tostring) + " " + .environment.declared + " " + .environment.detected')" = "tensoros-bench/1 true vm vm"
test "$(q '.api.latency_ms.n == 2 and .api.latency_ms.p50 == 250 and .api.generation_tps.mean == 42 and .api.prompt_tokens == 12')" = true
test "$(q '.llama_bench.results | map(.test + ":" + .backend) | join(" ")')" = "pp16:CPU tg4:CPU"
test "$(q '.llama_bench.results[0].tps_mean == 101.5 and .llama_bench.results[1].tps_mean == 20.25')" = true
test "$(q '.model.size_bytes == 14 and .boot_times_s.api_ready == 20.5 and .memory.model_loaded.ram_available_mb == 6979 and .memory.model_loaded.vram_used_mib == null')" = true
echo "tensor bench end to end (vm): passed"

bench_run "" cpu-hw
test "$RC" = 0 && test "$(q '.environment.declared + " " + .environment.detected')" = "unverified physical"
echo "tensor bench undeclared environment stays unverified: passed"

bench_run physical cpu-vm
test "$RC" = 2 && test ! -e "$E/svc.log"
echo "tensor bench refuses 'physical' on a detected VM: passed"

bench_run vm cpu-vm fail
test "$RC" = 1 && test "$(q '.complete == false and .llama_bench.exit_code == 3')" = true
test "$(tr '\n' ' ' < "$E/svc.log")" = "stop start "
echo "tensor bench llama-bench failure: incomplete, exit 1, server restarted: passed"

bench_run vm cpu-vm interrupt
test "$RC" != 0 && test -z "$JSON" && test "$(tr '\n' ' ' < "$E/svc.log")" = "stop start "
echo "tensor bench interrupted while the server is stopped: server restarted: passed"
