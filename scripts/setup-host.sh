#!/usr/bin/env bash
# Prepare Linux host for dockurr/windows + Feitian ePass2003 passthrough.
# Run with appropriate privileges for systemctl mask (sudo).

set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
if [[ -f "$REPO_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$REPO_ROOT/.env"
  set +a
fi

STORAGE_DIR="${STORAGE_DIR:-$HOME/.windows}"
SHARED_DIR="${SHARED_DIR:-$HOME/Windows}"

pass() { printf '%s\n' "  OK: $*"; }
fail() { printf '%s\n' "  FAIL: $*" >&2; }
warn() { printf '%s\n' "  WARN: $*" >&2; }

usb_lsusb_pattern() {
  if [[ -z "${USB_VENDOR:-}" || -z "${USB_PRODUCT:-}" ]]; then
    return 1
  fi
  printf '%s:%s' "${USB_VENDOR,,}" "${USB_PRODUCT,,}"
}

need_sudo() {
  if ! command -v sudo >/dev/null 2>&1; then
    fail "sudo not found; run as root or install sudo"
    exit 1
  fi
}

summary_ok=0
summary_fail=0

run_check() {
  local name="$1"
  shift
  printf '\n[%s]\n' "$name"
  if "$@"; then
    summary_ok=$((summary_ok + 1))
  else
    summary_fail=$((summary_fail + 1))
  fi
}

check_kvm() {
  if [[ -c /dev/kvm ]]; then
    pass "KVM device present (/dev/kvm)"
    return 0
  fi
  fail "No /dev/kvm — enable KVM in BIOS and ensure kvm module is loaded"
  return 1
}

check_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    fail "docker CLI not found"
    return 1
  fi
  if docker info >/dev/null 2>&1; then
    pass "Docker daemon reachable"
    return 0
  fi
  fail "Docker not running or permission denied (add user to docker group?)"
  return 1
}

mask_pcscd() {
  need_sudo
  if sudo systemctl stop pcscd.socket pcscd.service 2>/dev/null; then
    pass "Stopped pcscd.socket and pcscd.service"
  else
    warn "Could not stop pcscd (may already be inactive)"
  fi
  if sudo systemctl mask pcscd.socket pcscd.service; then
    pass "Masked pcscd.socket and pcscd.service"
    return 0
  fi
  fail "systemctl mask pcscd failed"
  return 1
}

check_usb_present() {
  local pat
  pat=$(usb_lsusb_pattern) || {
    fail "Set USB_VENDOR and USB_PRODUCT in .env (from lsusb)"
    return 1
  }
  if lsusb 2>/dev/null | grep -q "$pat"; then
    pass "USB token visible (lsusb $pat)"
    return 0
  fi
  fail "Token not found — plug in device and re-run"
  return 1
}

check_not_pcscd_group() {
  local line usb_path grp pat
  pat=$(usb_lsusb_pattern) || {
    fail "Set USB_VENDOR and USB_PRODUCT in .env"
    return 1
  }
  line=$(lsusb 2>/dev/null | grep "$pat" | head -1) || true
  if [[ -z "$line" ]]; then
    fail "Cannot check ownership — token not in lsusb"
    return 1
  fi
  usb_path=$(printf '%s' "$line" | sed -n 's/^Bus \([0-9]*\) Device \([0-9]*\).*/\/dev\/bus\/usb\/\1\/\2/p')
  if [[ -z "$usb_path" || ! -e "$usb_path" ]]; then
    fail "Could not resolve $usb_path from lsusb"
    return 1
  fi
  grp=$(stat -c '%G' "$usb_path" 2>/dev/null || true)
  if [[ "$grp" == "pcscd" ]]; then
    fail "Still owned by group pcscd: $usb_path — mask pcscd and replug"
    return 1
  fi
  pass "USB node not owned by pcscd ($usb_path → group $grp)"
  return 0
}

create_dirs() {
  mkdir -p "$STORAGE_DIR" "$SHARED_DIR"
  pass "Directories: $STORAGE_DIR, $SHARED_DIR"
  return 0
}

main() {
  printf '%s\n' "=== Host setup: Windows VM + Feitian USB ==="
  run_check "KVM" check_kvm
  run_check "Docker" check_docker
  run_check "Mask pcscd" mask_pcscd
  run_check "USB device present" check_usb_present
  run_check "USB not claimed by pcscd" check_not_pcscd_group
  run_check "Storage directories" create_dirs

  printf '\n=== Summary ===\n'
  printf '  Passed: %s\n' "$summary_ok"
  printf '  Failed: %s\n' "$summary_fail"
  if [[ "$summary_fail" -gt 0 ]]; then
    exit 1
  fi
  printf '\nNext: docker compose up -d (or docker run as in README)\n'
}

main "$@"
