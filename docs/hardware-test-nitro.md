# Real-hardware test: Acer Nitro ANV16 (RTX 5050)

> For the Debian-based v0.4, use [hardware-test-nitro-v0.4.md](hardware-test-nitro-v0.4.md).

One boot of v0.3 on the Nitro checks everything QEMU can't:

* the GPU path: driver, `-ngl auto` fitting, the RTX 50 CUDA code
* the hardware probe on real devices: Killer/Realtek Ethernet (`r8169`) and MediaTek MT7922 Wi-Fi
* exFAT on the real stick
* a request over a real LAN

It also completes the open Phase 2 acceptance items (#1, #2, #3 exFAT, #5, #7 LAN) and the TensorOS half of the memory comparison
(`docs/benchmarks/2026-11-15-memory-windows-vs-tensoros.md`).

Time: about 30 minutes. You need the USB stick (disk 2, "USB DISK 3.0"), a
network (Wi-Fi with a password, a phone hotspot, or an Ethernet cable), and a
second device on the same network (phone or another PC) for the LAN request.

## 1. Build and put v0.3 on the stick (from this laptop, in Windows)

1. In WSL: `bash scripts/build_all.sh` (skips work that's already done; ends with
   "Smoke test PASSED").
2. In an **Administrator** PowerShell, from the repo folder:
   ```
   scripts\write_usb.ps1 -DiskNumber 2 -UpdateOS
   ```
   Type `UPDATE 2` when asked. This replaces only the OS; the model, the API key and
   `tensoros.conf` stay.
   * If it says *"New OS files don't fit the boot partition"*, v0.3 is bigger than
     the partition v0.2 created. Run it without `-UpdateOS` instead (type
     `ERASE 2`). That **erases the stick**, including the model and API key; it's
     rewritten with v0.3 and the model.
3. Wi-Fi is set up on the Nitro itself (section 3), nothing to do here. (An
   `-UpdateOS` keeps your old `tensoros.conf`, which may still say
   `GPU_LAYERS=all`. That's fine on the Nitro: it has a supported GPU.)
4. Note the API key: it's in `.tensoros\api_key` on the `TENSOR_DATA` drive (only
   shown on screen on the first boot after a full write).
5. **Windows half of the memory comparison**, right before rebooting into TensorOS:
   open your usual apps (as you normally use the laptop), close WSL (`wsl --shutdown`)
   and VirtualBox, then in a normal PowerShell from the repo folder:
   ```
   powershell -ExecutionPolicy Bypass -File scripts\bench\windows_memory.ps1
   ```
   It saves `docs\benchmarks\raw\<date>-windows-memory.md`. Note which apps were open.

## 2. Prepare the laptop

Secure Boot can **stay on** (from v0.3 the stick is signed). No BIOS password and
no BitLocker suspend are needed: Windows' own boot isn't changed. Still, have the
BitLocker recovery key at hand, as for any USB boot.

1. With a cable: plug it in. With Wi-Fi: nothing to prepare.
2. If F12 doesn't show a boot menu: in the Acer BIOS (F2), Main tab, turn on
   **F12 Boot Menu**, then save and exit (F10).

## 3. Boot TensorOS

1. Power on, press **F12**, pick the USB stick.
   * **First boot only:** a blue screen says *Verification failed* / *Security
     Violation*. That's the Nitro meeting the TensorOS key. Press Enter, then in
     MokManager: **Enroll key from disk** → the `TENSOROS` volume →
     `TensorOS-key.cer` → **Continue** → **Yes** → **Reboot**. Press F12 again and
     pick the stick. (Steps also in `SECURE-BOOT.txt` on the stick.)
     **Photograph the blue screens** the first time: other testers will see them too.
2. In the GRUB menu, wait 3 s (or press `g`).
3. **Take a photo of the banner.** The lines that matter:
   * `hardware`: drivers loaded. Expect `r8169`, `mt7921e`, and the NVIDIA modules.
   * `AMD/Intel GPU`: `AMD Radeon 760M ... (integrated)`. It's found but not used:
     the RTX 5050 wins. The screen should keep working after the AMD driver takes
     over the display (photograph it if it goes black or garbled).
   * `GPU`: should name the RTX 5050 and 8 GB.
   * `network`: `eth0 <ip> (wired, r8169)`.
   * `data partition`: `(exfat)`.
   * `compute`: `GPU: NVIDIA GeForce RTX 5050 ...`.
   * `Secure Boot`: `on (firmware verified shim -> GRUB -> kernel); signed drivers only`.
     This is the first real test of the signed NVIDIA driver with Secure Boot on.
4. The **status screen** takes over (green **API READY** once the model is loaded).
   Photograph it. The `Compute` line should say how many layers are on the GPU: all
   of them (e.g. `29/29`) for Qwen3 1.7B. Press **b** to see the boot screen again.
   * **No cable? Wi-Fi now:** `Network` says NO NETWORK. Press **w**, pick your
     network by number, type its password and your country code. It should say
     `Connected: 192.168.x.x` within ~20 s; the status screen then shows
     `wlan0 ... (Wi-Fi "...", mt7921e)`. It's saved, so later boots connect by
     themselves. Photograph it if it fails (the message says why).
5. **Qwen3 8B** (the new default model; an `-UpdateOS` stick still has only 1.7B).
   In the shell, over the real network:
   ```
   tensor pull Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf
   tensor use models/Qwen3-8B-Q4_K_M.gguf
   ```
   This also tests `tensor pull` on real hardware (5 GB, checksum-verified). When the
   API is back, photograph `tensor status` and `cat /run/tensoros/compute.actual`:
   the 8B should fit entirely in the 8 GB (all layers on the GPU, e.g. `37/37`;
   if it says fewer, the context didn't fit next to the weights: note the numbers). Keep it for the steps below.

## 4. Check it works

From your phone or another PC on the same network (use the URL shown on screen and
your API key):

```
curl http://<ip>:8080/v1/chat/completions -H "Authorization: Bearer <key>" -H "Content-Type: application/json" -d "{\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}"
```

Or open `http://<ip>:8080` in a browser (web chat; it asks for the key).

**Benchmark** (the TensorOS half of the memory comparison, plus speed, latency and
the boot timeline). In the shell on the Nitro (press Enter), with the 8B loaded:

```
tensor bench
```

It takes about 5 minutes and briefly restarts the inference server (to measure
memory without a model and run llama-bench). The report is printed and saved on
the stick in `TENSOR_DATA\.tensoros\bench\`. Run it once more after a reboot if
you have time (two runs give a first idea of the variance).

Optional:
* **Self-test:** reboot and press `t` in GRUB. It runs the full self-test on screen
  and ends with `TENSOROS_SMOKE_PASS` or `TENSOROS_SMOKE_FAIL`.
* **Integrated GPU vs CPU** (data for the `GPU_INTEGRATED` default): in the shell,
  run each and photograph the tables (the API keeps running; this takes ~2 min):
  ```
  GGML_VK_VISIBLE_DEVICES=0 llama-bench -m /data/models/Qwen3-1.7B-Q8_0.gguf -dev Vulkan0 -ngl 99
  llama-bench -m /data/models/Qwen3-1.7B-Q8_0.gguf -dev none -ngl 0
  ```
  (`tensor status` lists the Vulkan devices; with only the 760M it's `Vulkan0`.)
* **Wi-Fi after a reboot** (if you set it up with **w**): reboot without a cable;
  it should connect by itself and show `wlan0 ... (Wi-Fi "YourNetworkName", mt7921e)`.

## 5. Afterwards

* Power off (`poweroff -f` in the shell, or hold the power button), remove the stick,
  and Windows boots as before. The enrolled TensorOS key stays in the laptop's
  shim key list; it only matters to software signed with it (MokManager can delete it).
* Plug the stick into Windows and send me `TENSOR_DATA\.tensoros\bench\*.md` (the
  benchmark reports), `TENSOR_DATA\.tensoros\hardware\*.txt` (the
  hardware report) and `TENSOR_DATA\.tensoros\events.log`, plus the photos.
