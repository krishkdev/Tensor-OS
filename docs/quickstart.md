# TensorOS quickstart

TensorOS turns a PC into a private, OpenAI-compatible AI server. You boot it from
a USB stick, and the API comes up on its own. Unplug the stick and the PC is your
normal PC again.

## 1. Boot

(No stick yet? Write an image first: [flashing.md](flashing.md).)

1. Plug the TensorOS USB stick into the PC and connect it to your network: an
   Ethernet cable, or Wi-Fi (see **Wi-Fi** below).
2. Start the PC, open the boot menu (often F12, F11, F8 or Esc), and pick the USB
   stick. UEFI and older legacy-BIOS PCs both work.
3. **Secure Boot on** (most PCs): the first boot on each PC asks you to trust the
   TensorOS key once. A blue screen says *Verification failed*; press Enter, choose
   **Enroll key from disk** → `TENSOROS` → `TensorOS-key.cer` → **Continue** →
   **Yes** → **Reboot**, then boot the stick again. (Also in `SECURE-BOOT.txt` on the
   stick.) With Secure Boot off this step doesn't appear.
4. Wait for **TensorOS API ready**. The screen shows:
   * `URL`: e.g. `http://192.168.1.50:8080/v1`
   * `API key`: shown on the first boot only. It is also saved on the USB stick in
     `.tensoros/api_key` (plug the stick into any computer to read it), and
     `tensor key` prints it on the TensorOS console.
   * `Compute`: GPU or CPU. TensorOS uses the best GPU it finds: an NVIDIA RTX
     20-series or newer, otherwise an AMD Radeon or Intel Arc graphics card
     (through Vulkan). Otherwise it runs on the CPU, and the screen says so. GPUs
     built into the processor are used only with `GPU_INTEGRATED=true` (they share
     the system RAM, so they're not always faster than the CPU).

## 2. Use the API

Every request needs the key: `Authorization: Bearer <key>`.

**curl**
```
curl http://192.168.1.50:8080/v1/chat/completions \
  -H "Authorization: Bearer $TENSOROS_KEY" -H "Content-Type: application/json" \
  -d '{"messages":[{"role":"user","content":"Hello!"}]}'
```

**Python** (`pip install openai`)
```python
from openai import OpenAI

client = OpenAI(base_url="http://192.168.1.50:8080/v1", api_key="<your key>")
r = client.chat.completions.create(
    model="Qwen3-8B-Q4_K_M",   # the name in `tensor status` (or GET /v1/models)
    messages=[{"role": "user", "content": "Hello!"}],
)
print(r.choices[0].message.content)
```

**JavaScript** (`npm install openai`)
```js
import OpenAI from "openai";

const client = new OpenAI({ baseURL: "http://192.168.1.50:8080/v1", apiKey: "<your key>" });
const r = await client.chat.completions.create({
  model: "Qwen3-8B-Q4_K_M",   // the name in `tensor status` (or GET /v1/models)
  messages: [{ role: "user", content: "Hello!" }],
});
console.log(r.choices[0].message.content);
```

Streaming (`stream: true`) works too. Tools that take an "OpenAI base URL" (e.g.
LangChain's `ChatOpenAI(base_url=..., api_key=...)`) work the same way.

**Web chat:** open `http://192.168.1.50:8080` in a browser and enter the key in its
settings.

> **Security:** the API is plain HTTP, so use it only on a network you trust. Don't
> forward its port to the internet. For an encrypted connection, use SSH (below).

## 3. Settings: `tensoros.conf`

The USB stick's `TENSOR_DATA` drive holds `tensoros.conf`. Edit it in Notepad (or
with `tensor config` on TensorOS); changes apply on the next boot.

| Setting | Meaning |
|---|---|
| `MODEL` | the `.gguf` file to serve, inside `models/` |
| `PORT` | API port (default 8080) |
| `CONTEXT` | context window in tokens (default 8192) |
| `GPU_LAYERS` | `auto` (default: best GPU if usable, else CPU), `all` (GPU or refuse), or a number |
| `GPU_INTEGRATED` | `false` (default) or `true`: also use a GPU built into the processor |
| `ALLOW_LAN` | `true`: reachable from the network; `false`: this machine only |
| `API_KEY` | empty: TensorOS generates one; or set your own (16+ characters) |
| `WIFI_SSID`, `WIFI_PASSWORD`, `WIFI_COUNTRY` | Wi-Fi, used when no cable is connected |

Invalid settings are refused with a clear message on screen. TensorOS never quietly
uses something else.

### Wi-Fi

On the machine: press **w** on the status screen (or run `tensor wifi`), pick your
network from the list, type the password. It connects right away and is saved for
every later boot. Or put it in `tensoros.conf` before the first boot:

```
WIFI_SSID=YourNetworkName
WIFI_PASSWORD=YourPassword
WIFI_COUNTRY=US
```
WPA2 and WPA3 are supported. Leave `WIFI_PASSWORD` empty for an open network.
Networks that also ask for a username (WPA-Enterprise, e.g. eduroam) aren't
supported yet. A connected Ethernet cable always wins.

## 4. Models

A ready stick has two models from Qwen (Apache 2.0):
* `Qwen3-8B-Q4_K_M` (5.0 GB, the default): a capable assistant. It fits entirely
  on an 8 GB GPU; on smaller GPUs or the CPU it works too, more slowly.
* `Qwen3-1.7B-Q8_0` (1.8 GB): small and fast, for quick tests or weak machines
  (`tensor use models/Qwen3-1.7B-Q8_0.gguf`).

Copy any other `.gguf` file into the `models` folder on the stick and set `MODEL=` in
`tensoros.conf`. Or, on TensorOS itself:

```
tensor pull Qwen/Qwen3-8B-GGUF Qwen3-8B-Q6_K.gguf   # download, checksum-verified
tensor models                                       # list what's on the stick
tensor use models/Qwen3-8B-Q6_K.gguf                 # switch to it
```

## 5. On the machine: the status screen and the `tensor` command

After boot, the machine's screen shows a status page: whether the API is ready,
the URL to connect to, the model, GPU or CPU, memory, network and recent events.
Keys: **Enter** shell, **k** show the API key, **c** chat, **l** server log,
**b** the boot screen again, **r** restart the inference server, **p** power off.

In the shell (or over SSH):

| Command | What it does |
|---|---|
| `tensor status` | API, model, GPU/CPU, VRAM, network, memory, SSH |
| `tensor logs [-f]` | inference server log; `tensor logs events` for crashes/restarts |
| `tensor chat` | chat with the model on the console |
| `tensor config` | edit `tensoros.conf`, check it, apply it |
| `tensor restart` | re-read the config and restart the inference server |
| `tensor key` | print the API key |

## 6. SSH (optional)

1. Put your public key (e.g. the contents of `~/.ssh/id_ed25519.pub`) in
   `ssh/authorized_keys` on the stick's `TENSOR_DATA` drive, then reboot.
2. Log in with `ssh root@192.168.1.50`. Only keys work; password logins are disabled.
3. For an encrypted API connection, forward the port:
   `ssh -N -L 8080:127.0.0.1:8080 root@192.168.1.50`, then use
   `http://127.0.0.1:8080/v1` on your own machine.

## What runs where

TensorOS is read-only: every boot is identical, and anything changed at runtime is
gone after a reboot. Only the `TENSOR_DATA` drive keeps data: models, config, the
API key, SSH host key, events log, and a hardware report per machine
(`.tensoros/hardware/`). Anyone holding the stick can read that drive, so keep it
safe.
