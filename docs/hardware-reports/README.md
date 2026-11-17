# Hardware reports

TensorOS writes a report on every boot to the USB stick:
`TENSOR_DATA/.tensoros/hardware/<vendor_model>.txt`. It lists the machine model,
CPU, GPUs, network chips, storage, the drivers TensorOS loaded and the devices it
couldn't use. It contains no serial numbers, MAC addresses or IP addresses.

Put reports people send in here (one `.txt` per machine model; rename if two
clash), then rebuild the list:

```
bash scripts/hwcompat.sh
```

That writes `docs/hardware-compatibility.md`. Reports from virtual machines are skipped.
