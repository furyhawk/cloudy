#!/usr/bin/env bash
set -euo pipefail

# Verify or restore a cloudy backup archive.
#
# Default mode extracts to a temporary directory and verifies the archive
# contents without touching live paths. Pass --restore to extract to / (the
# operator should stop affected stacks and snapshot /mnt/data first).
#
# Usage:
#   ./scripts/restore.sh <archive.tar.gz> [--verify]
#   ./scripts/restore.sh <archive.tar.gz> --restore

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "Usage: $0 <archive.tar.gz> [--verify|--restore]"
  exit 0
fi

ARCHIVE="${1:?archive path is required}"
MODE="${2:---verify}"

if [ ! -f "$ARCHIVE" ]; then
  echo "Archive not found: $ARCHIVE" >&2
  exit 1
fi

if [ -f "${ARCHIVE}.sha256" ]; then
  echo "Verifying checksum..."
  sha256sum -c "${ARCHIVE}.sha256" 2>/dev/null || shasum -a 256 -c "${ARCHIVE}.sha256"
fi

case "$MODE" in
  --verify)
    temp_dir="$(mktemp -d)"
    trap 'rm -rf "$temp_dir"' EXIT
    tar -xzf "$ARCHIVE" -C "$temp_dir"
    echo "Archive verified; extracted contents:"
    find "$temp_dir" -maxdepth 4 -print | sed "s#^$temp_dir##"
    ;;
  --restore)
    echo "Restoring $ARCHIVE to / ..."
    tar -xzpf "$ARCHIVE" -C /
    echo "Restore complete. Verify services and database consistency."
    ;;
  *)
    echo "Unknown mode: $MODE (use --verify or --restore)" >&2
    exit 2
    ;;
esac
