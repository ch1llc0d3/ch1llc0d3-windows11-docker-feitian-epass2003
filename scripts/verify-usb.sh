#!/usr/bin/env bash
# Diagnose Feitian passthrough: QEMU monitor "info usb" inside the container.

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ -f "$REPO_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.env"
  set +a
fi

CONTAINER_NAME="${CONTAINER_NAME:-windows-guest}"
MONITOR_CMD='info usb'
QEMU_USB_LABEL="${QEMU_USB_LABEL:-USB Token}"

usb_lsusb_pattern() {
  if [[ -z "${USB_VENDOR:-}" || -z "${USB_PRODUCT:-}" ]]; then
    return 1
  fi
  printf '%s:%s' "${USB_VENDOR,,}" "${USB_PRODUCT,,}"
}

nc_qemu() {
  # Prefer GNU netcat -q; fall back to busybox/openbsd -w
  if docker exec "$CONTAINER_NAME" bash -c 'command -v nc >/dev/null'; then
    docker exec "$CONTAINER_NAME" bash -c \
      "echo '$MONITOR_CMD' | nc -q 1 127.0.0.1 7100 2>/dev/null || echo '$MONITOR_CMD' | nc -w 2 127.0.0.1 7100 2>/dev/null" || true
  else
    echo "nc not found in container" >&2
    return 1
  fi
}

check_container_running() {
  local st
  st=$(docker inspect --format='{{.State.Status}}' "$CONTAINER_NAME" 2>/dev/null || echo "missing")
  if [[ "$st" == "running" ]]; then
    echo "Container $CONTAINER_NAME: running"
    return 0
  fi
  echo "Container $CONTAINER_NAME: $st (start it first)" >&2
  return 1
}

check_pcscd() {
  if systemctl is-enabled pcscd.socket 2>/dev/null | grep -q masked; then
    echo "pcscd.socket: masked (good for passthrough)"
    return 0
  fi
  echo "WARN: pcscd.socket is not masked — may steal CCID device" >&2
  return 0
}

check_usb_host() {
  local pat
  pat=$(usb_lsusb_pattern) || {
    echo "Set USB_VENDOR and USB_PRODUCT in .env" >&2
    return 1
  }
  if lsusb 2>/dev/null | grep -q "$pat"; then
    echo "Host lsusb: configured USB ID present ($pat)"
    return 0
  fi
  echo "Host lsusb: device $pat NOT found — plug in token" >&2
  return 1
}

main() {
  echo "=== USB passthrough verification ==="
  check_pcscd || true
  check_usb_host || true

  if ! check_container_running; then
    exit 1
  fi

  echo ""
  echo "QEMU monitor ($MONITOR_CMD) on 127.0.0.1:7100 inside container:"
  out=$(nc_qemu || true)
  printf '%s\n' "$out"

  if printf '%s' "$out" | grep -q "$QEMU_USB_LABEL"; then
    echo ""
    echo "PASS: '$QEMU_USB_LABEL' seen in QEMU USB info"
    exit 0
  fi

  echo ""
  echo "FAIL: '$QEMU_USB_LABEL' not in QEMU output (set QEMU_USB_LABEL in .env if your device string differs)"
  echo "Hints:"
  echo "  - Mask pcscd; replug USB; restart container"
  echo "  - Confirm docker run/compose has --device /dev/bus/usb and privileged"
  pat=$(usb_lsusb_pattern || true)
  [[ -n "$pat" ]] && echo "  - Run: lsusb | grep $pat"
  exit 1
}

main "$@"
