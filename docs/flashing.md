# Writing a TensorOS image to a USB stick

TensorOS comes as one image file in two versions:

| Image | Contents | Size to download | Stick |
|---|---|---|---|
| `tensoros-<version>-lite.img.xz` | the OS; add your own model | 1.3 GB (v0.4, Debian base with desktop); 722 MB (v0.3) | 8 GB or more (v0.4); 4 GB (v0.3) |
| `tensoros-<version>-ready.img.xz` | the OS + Qwen3 8B (the default model) | 6.0 GB (v0.4); 5.4 GB (v0.3) | 16 GB or more |

v0.4 (the Debian base) boots through UEFI only, with Secure Boot on or off; v0.3
also boots on legacy BIOS. v0.4 keeps room on the stick for a second copy of the
OS, for safe updates (`tensor update`), which is why it needs a bigger stick.

Writing the image **erases the whole stick**. Pick the right drive.

Check the download first. `SHA256SUMS` lists the checksum of every image; on
Windows: `Get-FileHash tensoros-...img.xz` (PowerShell), on macOS/Linux:
`sha256sum -c SHA256SUMS --ignore-missing`.

## Windows: Rufus

1. Start [Rufus](https://rufus.ie), choose the USB stick under **Device**.
2. **SELECT** the `.img.xz` file (no need to unpack it).
3. **START**, confirm that the stick will be erased, wait until it says READY.

## Windows, macOS, Linux: balenaEtcher

1. Start [balenaEtcher](https://etcher.balena.io): **Flash from file** → the `.img.xz`.
2. **Select target** → the USB stick. **Flash!**

## Linux / macOS: dd

Find the stick's device name first (`lsblk` on Linux, `diskutil list` on macOS)
and replace `/dev/sdX` (macOS: `/dev/rdiskN`, after `diskutil unmountDisk`):

```
xzcat tensoros-<version>-ready.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

## After writing

* The stick has two drives: `TENSOROS` (the OS; leave it alone) and `TENSOR_DATA`
  (settings and models). Before the first boot you can open `tensoros.conf` on
  `TENSOR_DATA` in Notepad, e.g. to set up Wi-Fi.
* **The first boot takes a few minutes longer:** TensorOS grows `TENSOR_DATA` to
  use the whole stick (the image only contains as much as it needs). The screen
  says so; don't turn the PC off meanwhile. It needs about as much free RAM as
  the data on the stick plus 1 GB (Ready: about 6 GB free RAM; Lite: almost none). With less, it skips this and tries
  again next boot; everything works anyway, only part of the stick is used.
* Then continue with [quickstart.md](quickstart.md): boot menu, Secure Boot key
  (once per PC), API URL and key on screen.

## Lite: adding a model

Copy a `.gguf` file into `models` on `TENSOR_DATA` and set `MODEL=models/<file>.gguf`
in `tensoros.conf`. Or boot TensorOS (with a network) and run
`tensor pull Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf`, then
`tensor use models/Qwen3-8B-Q4_K_M.gguf`.
