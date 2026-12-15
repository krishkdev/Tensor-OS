# Benchmarks

Every number TensorOS uses in docs or marketing comes from a file in this folder
(CLAUDE.md, "Benchmarking" and "Positioning rules"). Raw tool output goes in
`raw/`; a write-up that compares runs gets its own dated file here.

## Tools

| What | Where it runs | Tool |
|---|---|---|
| Memory with the model loaded and without, API latency p50/p99, time to first token, generation speed, llama-bench (prompt 512 / generate 128, mean ± sd over 5 runs), model load time, boot timeline (UEFI firmware → kernel → `/init` → drivers → data → network → API ready) | TensorOS (console or SSH) | `tensor bench` (report saved in `TENSOR_DATA/.tensoros/bench/`) |
| Windows baseline: VRAM and RAM held by Windows and your apps, no model | Windows | `scripts\bench\windows_memory.ps1` (saves to `raw/`) |

`tensor bench` also writes the same results as JSON next to the report
(`.json`, schema `tensoros-bench/1`; missing numbers are `null`, `complete` is
false and the exit code 1 when a step failed). Every report records the
environment twice: **declared** by the operator (`TENSOR_BENCH_ENV=vm` or
`physical`; default `unverified`) and **detected** by `tensor-envdetect`
(`vm` from systemd-detect-virt, the CPU `hypervisor` flag or a VM vendor in DMI;
`physical` only means none of these were found; `unknown` otherwise). A
`physical` declaration on a detected VM is refused. Only results declared
`physical` and detected `physical` may be quoted as real-hardware numbers.

Both memory tools use the same method: 5 samples, 2 s apart, mean ± sd; VRAM from
`nvidia-smi` memory.used.

## Rules

* **Same machine, same model file and quantization, same llama.cpp build and flags**
  when comparing.
* **Memory: compare against the OS the machine would otherwise run** (Windows,
  desktop Linux) with the apps people really have open, and say which. Not against
  Ubuntu Server.
* Repeat runs (different boots) before quoting a number; give the mean and the spread.
* A `tensor bench --quick` report (it says so at the top) is a self-test, not a measurement.

## Not covered yet

* TensorOS vs. a stock headless Ubuntu Server with the same llama-server build
  (Phase 5): needs that install on the same machine.
* Concurrent load (several clients at once): `tensor bench` measures one request at a time.
* Power consumption: needs an external meter.
* Firmware timing: only on PCs whose UEFI publishes the ACPI FPDT table.

## Results so far

* [2026-11-15 memory: Windows vs TensorOS](2026-11-15-memory-windows-vs-tensoros.md): Windows half measured; TensorOS half pending (Nitro test).
* [2026-11-15 v0.3 SquashFS vs v0.2 initramfs](2026-11-15-v0.3-squashfs-vs-v0.2-initramfs.md): QEMU.
