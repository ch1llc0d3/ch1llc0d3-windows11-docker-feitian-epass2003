#!/usr/bin/env bash
# Restore pcscd on the host; optionally stop/remove the Windows container.

set -euo pipefail

CONTAINER_NAME="${CONTAINER_NAME:-windows-guest}"

need_sudo() {
  if ! command -v sudo >/dev/null 2>&1; then
    echo "sudo not found; run as root" >&2
    exit 1
  fi
}

unmask_pcscd() {
  need_sudo
  sudo systemctl unmask pcscd.socket pcscd.service
  echo "Unmasked pcscd.socket and pcscd.service"
  sudo systemctl start pcscd.socket 2>/dev/null || true
  echo "Started pcscd.socket (if available)"
}

remove_container() {
  if ! command -v docker >/dev/null 2>&1; then
    echo "docker not installed; skipping container step"
    return 0
  fi
  if docker inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
    docker stop "$CONTAINER_NAME"
    docker rm "$CONTAINER_NAME"
    echo "Stopped and removed container: $CONTAINER_NAME"
  else
    echo "No container named $CONTAINER_NAME"
  fi
}

usage() {
  printf '%s\n' "Usage: $0 [--remove-container]"
  printf '%s\n' "  Default: unmask and start pcscd only."
  printf '%s\n' "  --remove-container: docker stop/rm $CONTAINER_NAME"
}

main() {
  if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
  fi

  unmask_pcscd

  if [[ "${1:-}" == "--remove-container" ]]; then
    remove_container
  fi
}

main "$@"
