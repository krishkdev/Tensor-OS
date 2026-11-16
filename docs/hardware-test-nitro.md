# Real-hardware test: Acer Nitro ANV16 (RTX 5050)

One boot of v0.3 on the Nitro checks everything QEMU can't:

* the GPU path: driver, `-ngl auto` fitting, the RTX 50 CUDA code
* the hardware probe on real devices: Killer/Realtek Ethernet (`r8169`) and MediaTek MT7922 Wi-Fi
* exFAT on the real stick
* a request over a real LAN

It also completes the open Phase 2 acceptance items (#1, #2, #3 exFAT, #5, #7 LAN) and the TensorOS half of the memory comparison
(`docs/benchmarks/2026-11-15-memory-windows-vs-tensoros.md`).

Time: about 30 minutes. You need the USB stick (disk 2, "USB DISK 3.0"), an
Ethernet cable to your router, and a second device on the same network (phone
or another PC) for the LAN request.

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
3. Optional, to test Wi-Fi too: open `tensoros.conf` on the `TENSOR_DATA` drive in
   Notepad and add (your network's real name and password):
   ```
   WIFI_SSID=YourNetworkName
   WIFI_PASSWORD=YourPassword
   WIFI_COUNTRY=IN
   ```
   An `-UpdateOS` keeps your old `tensoros.conf`, which may still say
   `GPU_LAYERS=all`. That's fine on the Nitro (it has a supported GPU).
4. Note the API key: it's in `.tensoros\api_key` on the `TENSOR_DATA` drive (only
   shown on screen on the first boot after a full write).

## 2. Prepare the laptop

Secure Boot can **stay on** (from v0.3 the stick is signed). No BIOS password and
no BitLocker suspend are needed: Windows' own boot isn't changed. Still, have the
BitLocker recovery key at hand, as for any USB boot.

1. Plug in the Ethernet cable.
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
   * `not used`: should list only the AMD Radeon 760M (that GPU isn't used for AI yet).
   * `GPU`: should name the RTX 5050 and 8 GB.
   * `network`: `eth0 <ip> (wired, r8169)`.
   * `data partition`: `(exfat)`.
   * `compute`: `GPU: NVIDIA GeForce RTX 5050 ...`.
   * `Secure Boot`: `on (firmware verified shim -> GRUB -> kernel); signed drivers only`.
     This is the first real test of the signed NVIDIA driver with Secure Boot on.
4. Wait for **"TensorOS API ready"**. Photograph that block. The `Compute :` line
   should say how many layers are on the GPU: all of them (e.g. `29/29`) for Qwen3 1.7B.

## 4. Check it works

From your phone or another PC on the same network (use the URL shown on screen and
your API key):

```
curl http://<ip>:8080/v1/chat/completions -H "Authorization: Bearer <key>" -H "Content-Type: application/json" -d "{\"messages\":[{\"role\":\"user\",\"content\":\"Hello\"}]}"
```

Or open `http://<ip>:8080` in a browser (web chat; it asks for the key).

In the debug shell on the Nitro (press Enter), run these and photograph the output:

```
nvidia-smi --query-gpu=name,memory.used,memory.total --format=csv
free -m
cat /run/tensoros/compute.actual
```

The first two are the TensorOS numbers for the memory comparison.

Optional:
* **Self-test:** reboot and press `t` in GRUB. It runs the full self-test on screen
  and ends with `TENSOROS_SMOKE_PASS` or `TENSOROS_SMOKE_FAIL`.
* **Wi-Fi:** unplug the cable and reboot (with `WIFI_SSID` set). The banner should
  show `wlan0 ... (Wi-Fi "YourNetworkName", mt7921e)`.

## 5. Afterwards

* Power off (`poweroff -f` in the shell, or hold the power button), remove the stick,
  and Windows boots as before. The enrolled TensorOS key stays in the laptop's
  shim key list; it only matters to software signed with it (MokManager can delete it).
* Plug the stick into Windows and send me `TENSOR_DATA\.tensoros\hardware\*.txt` (the
  hardware report) and `TENSOR_DATA\.tensoros\events.log`, plus the photos.
