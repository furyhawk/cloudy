#!/usr/bin/env bash
set -euo pipefail

# Backup the Swarm configuration and selected data paths on the Swarm manager.
#
# The full /mnt/data tree is intentionally not archived by default (it is large
# and lives on CephFS; use CephFS snapshots or pass --path explicitly). This
# script archives configuration, credentials files with 0600 permissions and
# any paths requested with --path, then writes a sha256 checksum.
#
# Usage:
#   ./scripts/backup.sh [--dry-run] [--output DIR] [--path /mnt/data/dir]...
#   SWARM_HOST=root@192.168.50.250 ./scripts/backup.sh
#
# Database logical dumps are documented in the backup/restore runbook.

cd "$(dirname "${BASH_SOURCE[0]}")/.."

if [ -n "${SWARM_HOST:-}" ] && [ "${CLOUDY_REMOTE:-0}" != "1" ]; then
  quoted_args=""
  for arg in "$@"; do
    quoted_args+="$(printf '%q ' "$arg")"
  done
  exec ssh "$SWARM_HOST" "CLOUDY_REMOTE=1 bash -s -- $quoted_args" <"$0"
fi

DRY_RUN=0
OUTPUT_DIR="${BACKUP_DIR:-/root/backups}"
EXTRA_PATHS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --output)
      OUTPUT_DIR="${2:?--output requires a directory}"
      shift 2
      ;;
    --path)
      EXTRA_PATHS+=("${2:?--path requires a path}")
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--output DIR] [--path PATH]..."
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

DEFAULT_PATHS=(
  /mnt/data/config
  /mnt/data/traefik/acme.json
  /mnt/data/grafana
  /mnt/data/prometheus
  /root/cloudy/swarm/env/prod.env
)
PATHS=()
for path in "${DEFAULT_PATHS[@]}" "${EXTRA_PATHS[@]}"; do
  if [ -e "$path" ]; then
    PATHS+=("$path")
  else
    echo "Skipping missing path: $path" >&2
  fi
done

if [ "${#PATHS[@]}" -eq 0 ]; then
  echo "No backup paths exist on this host." >&2
  exit 1
fi

stamp="$(date +%Y%m%d-%H%M%S)"
archive="${OUTPUT_DIR%/}/cloudy-config-${stamp}.tar.gz"
checksum="${archive}.sha256"

printf 'Backup archive: %s\n' "$archive"
for path in "${PATHS[@]}"; do
  printf '  + %s\n' "$path"
done

if [ "$DRY_RUN" -eq 1 ]; then
  echo "[dry-run] no files written"
  exit 0
fi

umask 077
mkdir -p "$OUTPUT_DIR"
tar -czf "$archive" -P "${PATHS[@]}"
sha256sum "$archive" >"$checksum" 2>/dev/null || shasum -a 256 "$archive" >"$checksum"
chmod 600 "$archive" "$checksum"
echo "Backup complete: $archive"
