# Real-hardware test: v0.4 (Debian base) on the Acer Nitro ANV16 (RTX 5050)

The first boot of the Debian-based TensorOS on a real PC. QEMU can't test these:

* Secure Boot on a real PC with Debian's boot chain (no key enrollment for the OS)
* the NVIDIA driver, signed with the TensorOS key: enroll the key once, then the RTX 5050
* the desktop on the AMD Radeon 760M while the RTX 5050 does the AI work
* MediaTek MT7922 Wi-Fi through NetworkManager, the first-boot growing on a real stick
* an API request from another device on the network, and `tensor bench`

It also covers the open Phase 2 items (#1, #2, #3 exFAT, #5, #7 LAN) on the new base.
(The v0.3 checklist is `docs/hardware-test-nitro.md`.)

Time: about 40 minutes. You need the USB stick (disk 2, "USB DISK 3.0", 31 GB), your
Wi-Fi password, and a phone or other PC on the same Wi-Fi.

## 1. Write the image (in Windows, on this laptop)

Prepared already: `C:\Users\krish\TensorOS-images\tensoros-v0.4-dev-ready.img.xz`
(6.0 GB, checksum checked), with the Qwen3 8B model inside. The stick's old settings
and API key are backed up in `C:\Users\krish\TensorOS-stick-backup-2026-11-17`.

**Writing erases the whole stick.** In Rufus, the device must be the 31 GB
"USB DISK 3.0" (drives E: TENSOROS and F: TENSOR_DATA today), not anything else.

1. Download Rufus from rufus.ie (portable is fine) and start it.
2. **Device:** the 31 GB USB stick. **Boot selection:** SELECT →
   the `.img.xz` file above. Leave the other options as they are.
3. **START**. If Rufus asks *ISO or DD mode*, pick **DD image**. Confirm that the stick is
   erased. It takes ~10 minutes.
   (balenaEtcher works the same way: Flash from file → the `.img.xz` → the stick → Flash.)
4. Windows may say a drive needs formatting: **Cancel** (it's normal, the TENSOROS
   drive layout is fine).
5. Optional, the **Windows half of the memory comparison**, right before rebooting:
   open your usual apps, `wsl --shutdown`, then in PowerShell from the repo folder:
   `powershell -ExecutionPolicy Bypass -File scripts\bench\windows_memory.ps1`.

## 2. First boot

Secure Boot stays **on**. Have the BitLocker recovery key at hand, as for any USB boot.

1. Power on, press **F12**, pick the USB stick. (No F12 menu: BIOS (F2) → Main →
   **F12 Boot Menu** on, F10.)
2. GRUB menu: wait 3 s (or press `g`). **No blue screen should appear:** the OS is
   signed by Debian, which the Nitro already trusts. If one appears, photograph it.
3. First boot only: *"growing the data partition to the whole USB stick"*, a few
   minutes (it copies the 5 GB model through RAM). Don't turn the PC off.
4. The **desktop** appears (panel at the top). **Photograph it.** If the screen goes
   black or garbled when the AMD driver takes over, photograph that, then reboot and
   pick the **text mode** entry (`x`) in GRUB for the rest of the test.
5. **Wi-Fi:** click the network icon in the panel and join your network. (Or in a
   terminal: `tensor wifi`. Or on the status screen, `w`.)

## 3. Turn on the NVIDIA driver (once per PC)

With Secure Boot on, the PC has to trust the TensorOS key before the NVIDIA driver
loads. Until then TensorOS runs on the CPU and the status says so: **check that it
does** (panel item or `tensor status`: *RUNNING ON CPU* with the reason).

1. Open the status screen (Ctrl+Alt+F2; back to the desktop with Ctrl+Alt+F1), press **n**,
   answer **y** to reboot. (Or in a terminal: `sudo tensor nvidia enroll`, then reboot.)
2. A blue **MokManager** screen appears before TensorOS: *Perform MOK management* →
   **Enroll MOK** → Continue → **Yes** → password **`tensoros`** → **Reboot**.
   Photograph these screens: every tester sees them.
3. F12 → the stick again. Now the status should show the RTX 5050.

## 4. What to check and photograph

Open a terminal (panel menu → Terminal) and run `tensor status`. Photograph it, or
save it: `tensor status | sudo tee /data/status.txt` (it lands on the TENSOR_DATA drive).

| Check | Expected |
|---|---|
| Secure Boot | `on (... signed by Debian); lockdown integrity` |
| GPU | NVIDIA GeForce RTX 5050, 8 GB; NVIDIA driver loaded |
| Compute | GPU, layers e.g. `37/37` for Qwen3 8B (all of them) |
| AMD/Intel GPU | Radeon 760M found, not used for AI (runs the desktop) |
| Network | `wlan0 192.168.x.x` (Wi-Fi) |
| Data partition | `(exfat)`, ~25 GB free (grown to the whole stick) |
| API | ready, with the API key (shown on the first boot; also `tensor key`) |

Then:
1. **Chat on the machine:** panel menu → Chat (web), or `tensor chat` in a terminal.
2. **From your phone** (same Wi-Fi), in a browser: `http://<the IP>:8080` (web chat; enter the
   API key in its settings when it asks). That's the "request over a real LAN" check.
3. **Benchmark:** `tensor bench` in a terminal (~5 min). The report goes to
   `.tensoros/bench/` on TENSOR_DATA.
4. **Crash recovery:** `sudo pkill -9 llama-server`; the API is back within a minute
   (`tensor status`).
5. `tensor update status`: should say copy a, the other copy empty.
6. **Reboot** (panel menu → Reboot): it comes back by itself with the same API key,
   no growing this time.

## 5. Back in Windows

Unplug the stick and boot normally. Plug the stick in: the `TENSOR_DATA` drive has
`.tensoros\hardware\*.txt` (hardware report), `.tensoros\bench\*.md` and
`.tensoros\events.log`. Send me those files and the photos; they become the first
entry of the hardware compatibility list and the first real benchmark.

## If something goes wrong

* **No boot at all / back to Windows:** F12 menu, is the stick listed (as UEFI)?
  Photograph the boot menu.
* **Stuck on the boot screen:** reboot, pick `x` (text mode); if that fails too, `u`
  (CPU only, no GPU drivers). Photograph where it stops.
* **Wi-Fi doesn't connect:** `tensor wifi` shows the reason; `nmcli device` too.
* `tensor logs` shows the inference server's log.
