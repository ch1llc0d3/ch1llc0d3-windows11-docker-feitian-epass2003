# Windows 11 in Docker with USB CCID / smartcard passthrough

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

## Overview

This repository documents how to run **Windows 11** inside **Docker** using [dockurr/windows](https://github.com/dockur/windows), which runs **QEMU/KVM** under the hood. The goal is **USB passthrough** of a **CCID cryptographic token** (smartcard / USB crypto device) for digital signature workflows—for example national **e-signature** stacks that expect a vendor PKCS#11 stack on the guest.

**Target host:** Arch Linux (rolling). The same patterns apply to any **systemd-based** Linux distribution where `pcscd` can claim CCID devices.

**Privacy:** USB vendor/product IDs, container name, and credentials live only in **`.env`** (gitignored). Copy `.env.example` → `.env` and fill in values from `lsusb`; do not commit `.env`.

## Prerequisites

- **Docker Engine 29+** (not Docker Desktop on Linux)
- **KVM**: `/dev/kvm` must exist and your user must be able to use it
- **Image:** `dockurr/windows` **v5.14+**
- **Hardware:** A USB **CCID** token supported by your Windows signing software
  - Find **`USB_VENDOR`** and **`USB_PRODUCT`** (4-digit hex each, no `0x`) from `lsusb` while the device is plugged in
  - Optional: note the USB product string reported in QEMU `info usb` and set **`QEMU_USB_LABEL`** in `.env` if it differs from the default used by `scripts/verify-usb.sh`

## The Problem: pcscd Steals the USB Device

This is the main trap and why this repo exists.

On systemd-based distros, **`pcscd.socket`** is often enabled by default. When a **CCID** USB device is plugged in, udev rules (e.g. `/usr/lib/udev/rules.d/92_pcscd_ccid.rules`) match interface class **`0x0b`** (Chip/SmartCard). That **socket-activates** `pcscd` via `/run/pcscd/pcscd.comm`.

`pcscd` then opens the reader **exclusively** and udev may set ownership to **`root:pcscd`**. QEMU’s **`-device usb-host,...`** passthrough then **fails silently**: little or nothing obvious in logs, and the device simply **never appears** in the Windows guest.

**Typical symptom:** signing software shows an **empty token list**, with no clear error on host or guest.

**Fix direction:** Do not let `pcscd` own the token on the host while the VM needs raw USB access—either **mask `pcscd`** (simplest) or use a **narrow udev override** for your VID/PID (see [`udev/99-usb-no-pcscd.rules.example`](udev/99-usb-no-pcscd.rules.example)).

## Setup Instructions

### Step 0: Configure `.env`

```bash
cp .env.example .env
# Edit .env: set USB_VENDOR, USB_PRODUCT from lsusb; strong PASSWORD; optional CONTAINER_NAME, QEMU_USB_LABEL
```

### Step 1: Disable pcscd on the host

```bash
sudo systemctl stop pcscd.socket pcscd.service
sudo systemctl mask pcscd.socket pcscd.service
```

### Step 2: Verify the USB device is available

```bash
lsusb
# Find your token line; note ID vvvv:pppp → put vvvv and pppp into .env as USB_VENDOR / USB_PRODUCT

# Replace BUS and DEV with your bus/device numbers from lsusb:
ls -la /dev/bus/usb/BUS/DEV
# After masking pcscd, this should NOT be group-owned by pcscd
```

### Step 3: Create storage directories

```bash
mkdir -p ~/.windows
mkdir -p ~/Windows   # shared folder → appears as D:\ in the VM
```

### Step 4: Run the container

**Option A — `docker run`:** load `.env` first, then substitute variables (example assumes `set -a; source .env; set +a` in bash):

```bash
set -a && source .env && set +a
docker run -d \
  --name "${CONTAINER_NAME}" \
  --privileged \
  -p "127.0.0.1:${NOVNC_PORT:-8006}:8006" \
  -p "127.0.0.1:${RDP_PORT:-3389}:3389/tcp" \
  -p "127.0.0.1:${RDP_PORT:-3389}:3389/udp" \
  -v "${STORAGE_DIR:-$HOME/.windows}:/storage" \
  -v "${SHARED_DIR:-$HOME/Windows}:/shared" \
  --device /dev/kvm \
  --device /dev/net/tun \
  --device /dev/bus/usb \
  -e VERSION="${VERSION}" \
  -e USERNAME="${USERNAME}" \
  -e PASSWORD="${PASSWORD}" \
  -e RAM_SIZE="${RAM_SIZE}" \
  -e DISK_SIZE="${DISK_SIZE}" \
  -e CPU_CORES="${CPU_CORES}" \
  -e TZ="${TZ}" \
  -e "ARGUMENTS=-rtc base=localtime,clock=host,driftfix=slew -device usb-host,bus=xhci.0,vendorid=0x${USB_VENDOR},productid=0x${USB_PRODUCT}" \
  dockurr/windows
```

**Option B — Docker Compose:** with `.env` filled in:

```bash
docker compose up -d
```

### Step 5: Access Windows

- **noVNC:** http://127.0.0.1:8006/ (or `NOVNC_PORT` from `.env`)
- **RDP:** `127.0.0.1:3389` (or `RDP_PORT`) — use **`USERNAME`** / **`PASSWORD`** from `.env`

### Step 6: Guest software

Install your token’s Windows drivers and signing application inside the guest. Put installers in **`~/Windows`** on the host; they show up on **`D:\`** in the VM.

### Host automation

`setup-host.sh` must **mask** `pcscd` (needs root). Scripts auto-load `.env` from the repo root when present.

```bash
sudo ./scripts/setup-host.sh              # checks + mask pcscd + dirs
./scripts/verify-usb.sh                   # QEMU monitor: confirm USB label
sudo ./scripts/teardown-host.sh           # unmask pcscd
sudo ./scripts/teardown-host.sh --remove-container   # also docker stop/rm
```

Set **`CONTAINER_NAME`** in `.env` to match the running container (default: `windows-guest`).

## Key Technical Details

### Why `bus=xhci.0` and not `pci-ohci`

- `dockurr/windows` already creates a **`qemu-xhci`** USB 3 controller (`id=xhci`, e.g. `p2=7,p3=7`).
- Adding **`pci-ohci`** introduces a **second** USB controller (USB 1.1) and can cause confusing conflicts.
- Correct approach: attach **`-device usb-host`** to the existing bus: **`bus=xhci.0`**.
- Typical dockurr XHCI fragment: `-device qemu-xhci,id=xhci,p2=7,p3=7`

### The `ARGUMENTS` environment variable

dockurr **appends** `ARGUMENTS` to the QEMU command line. Here we add:

- **`-rtc base=localtime,clock=host,driftfix=slew`** — sane guest clock
- **`-device usb-host,bus=xhci.0,vendorid=0xVVVV,productid=0xPPPP`** — passthrough by VID/PID from `.env`

### Container internals (reference)

| Component | Notes |
|-----------|--------|
| Image | `dockurr/windows:latest` (e.g. v5.14, MIT) |
| QEMU | e.g. v10.0.x inside the image |
| Machine | `q35` + KVM |
| Display | `virtio` VGA |
| Disk | `virtio-scsi`, raw image at `/storage/data.img` |
| Network | TAP + `virtio-net-pci` |
| Monitor | Telnet **`localhost:7100`** inside the container |

## Optional: udev instead of masking all of pcscd

Copy and edit [`udev/99-usb-no-pcscd.rules.example`](udev/99-usb-no-pcscd.rules.example) (replace **`VVVV`** / **`PPPP`** with your IDs), then:

```bash
sudo cp udev/99-usb-no-pcscd.rules /etc/udev/rules.d/
sudo udevadm control --reload-rules
sudo udevadm trigger
```

Then you may run `pcscd` for **other** readers while this device stays available for QEMU. Masking `pcscd` is still the most predictable approach if you only care about this one token.

## Tests

### Pre-flight checks

Use the values from your `.env` for `lsusb` / `docker` checks. After `set -a && source .env && set +a`:

```bash
# 1. KVM available
test -c /dev/kvm && echo "PASS: KVM available" || echo "FAIL: No /dev/kvm"

# 2. Docker running
docker info > /dev/null 2>&1 && echo "PASS: Docker running" || echo "FAIL: Docker not running"

# 3. pcscd is masked
systemctl is-enabled pcscd.socket 2>/dev/null | grep -q masked && echo "PASS: pcscd masked" || echo "FAIL: pcscd not masked"

# 4. USB device visible (vvvv:pppp from .env)
lsusb | grep -qi "${USB_VENDOR}:${USB_PRODUCT}" && echo "PASS: USB ID visible" || echo "FAIL: USB ID not found"

# 5. Device not owned by pcscd
USB_PATH=$(lsusb | grep -i "${USB_VENDOR}:${USB_PRODUCT}" | sed 's/Bus \([0-9]*\) Device \([0-9]*\).*/\/dev\/bus\/usb\/\1\/\2/')
stat -c '%G' "$USB_PATH" | grep -q pcscd && echo "FAIL: Device owned by pcscd" || echo "PASS: Device not claimed by pcscd"
```

### Post-launch checks

```bash
# 1. Container running
docker inspect --format='{{.State.Status}}' "${CONTAINER_NAME}" | grep -q running && echo "PASS: Container running" || echo "FAIL: Container not running"

# 2. QEMU booted
docker logs "${CONTAINER_NAME}" 2>&1 | grep -q "Windows started successfully" && echo "PASS: Windows booted" || echo "FAIL: Windows not booted"

# 3. USB visible in QEMU (match QEMU_USB_LABEL from .env or default)
docker exec "${CONTAINER_NAME}" bash -c 'echo "info usb" | nc -q 1 localhost 7100 2>/dev/null' | grep -q "${QEMU_USB_LABEL:-USB Token}" && echo "PASS: USB string in QEMU" || echo "FAIL: USB string NOT in QEMU"

# 4. noVNC accessible
curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${NOVNC_PORT:-8006}/" | grep -q 200 && echo "PASS: noVNC accessible" || echo "FAIL: noVNC not reachable"
```

## Troubleshooting

| Symptom | Cause | Fix |
|--------|--------|-----|
| Empty token list in guest signing app | Host `pcscd` grabbed the device | `sudo systemctl stop pcscd.socket pcscd.service && sudo systemctl mask pcscd.socket pcscd.service`, then recreate the container |
| Still empty; `pcscd` masked | Replug changed bus/dev nodes | `vendorid`/`productid` passthrough still works; restart the container after replug if needed |
| noVNC “Failed to connect to server” | Container stopped or crashed | `docker logs "${CONTAINER_NAME}"`, fix and recreate |
| QEMU `info usb` missing your device string | Passthrough not active or wrong `QEMU_USB_LABEL` | Confirm `--device /dev/bus/usb` and `--privileged`; run `info usb` manually and set `QEMU_USB_LABEL` |
| Windows BSOD / boot loop | BTRFS / storage quirks | Prefer ext4 for `STORAGE_DIR` if you see storage warnings |
| Driver install blocked (signing) | Driver signature policy | Admin CMD: `bcdedit /set nointegritychecks on` and `bcdedit /set testsigning on`, reboot |

## Security notes

- **VID/PID are not secret keys**—they identify the device **model**, like a PCI ID. They still reveal which hardware you use, so this repo keeps them out of git and only in `.env`.
- **Real secrets** are the **PIN** and **keys inside the token**, and your **VM password**. Use a strong `PASSWORD` in `.env` and keep `.env` off public repos.
- The VM runs **privileged** with **USB passthrough**; treat the host and who can run Docker accordingly.

## Reference host (example)

- **OS:** Arch Linux, kernel 6.19.x  
- **Docker:** 29.x  
- **CPU:** example: Intel mobile i7-class  
- **dockurr/windows:** v5.14, QEMU 10.0.x  

## License

MIT — see [LICENSE](LICENSE).
