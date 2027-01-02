#!/usr/bin/env bash
set -euo pipefail

# Sync stack configuration files to the Swarm host (SWARM_HOST set) or to the
# local /mnt/data layout (SWARM_HOST empty). Modes: --check/--dry-run only
# report differences without writing.
#
# Usage:
#   SWARM_HOST=root@192.168.50.250 ./scripts/sync-config.sh traefik
#   ./scripts/sync-config.sh --dry-run grafana

cd "$(dirname "${BASH_SOURCE[0]}")/.."

DRY_RUN=0
if [ "${1:-}" = "--dry-run" ] || [ "${1:-}" = "--check" ]; then
  DRY_RUN=1
  shift
fi

TARGET="${1:-}"
if [ -z "$TARGET" ]; then
  echo "Usage: $0 [--dry-run] <traefik|crowdsec|glance|grafana|prometheus|homeassistant|mailserver|forgejo|searxng|weknora|affine|any|all>" >&2
  exit 2
fi

SWARM_HOST="${SWARM_HOST:-}"

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

ensure_dir() {
  local path="$1"
  if [ -n "$SWARM_HOST" ]; then
    run ssh "$SWARM_HOST" "mkdir -p '$path'"
  else
    run mkdir -p "$path"
  fi
}

copy_file() {
  local src="$1" dest="$2"
  ensure_dir "$(dirname "$dest")"
  if [ ! -f "$src" ]; then
    echo "Missing source file: $src" >&2
    exit 1
  fi
  if [ -n "$SWARM_HOST" ]; then
    run scp "$src" "${SWARM_HOST}:${dest}"
  else
    if cmp -s "$src" "$dest" 2>/dev/null; then
      return 0
    fi
    run cp "$src" "$dest"
  fi
}

copy_mode() {
  local path="$1" mode="$2"
  if [ -n "$SWARM_HOST" ]; then
    run ssh "$SWARM_HOST" "chmod $mode '$path'"
  else
    run chmod "$mode" "$path"
  fi
}

sync_traefik() {
  local config="${TRAEFIK_DYNAMIC_CONFIG:-./swarm/traefik/services.yml}"
  echo "Setting up traefik dynamic config on host..."
  ensure_dir /mnt/data/config/traefik
  ensure_dir /mnt/data/traefik
  if [ -n "$SWARM_HOST" ]; then
    run ssh "$SWARM_HOST" 'test -f /mnt/data/traefik/acme.json || { touch /mnt/data/traefik/acme.json && chmod 600 /mnt/data/traefik/acme.json; }'
  else
    if [ ! -f /mnt/data/traefik/acme.json ]; then
      run touch /mnt/data/traefik/acme.json
      copy_mode /mnt/data/traefik/acme.json 600
    fi
  fi
  copy_file "$config" /mnt/data/config/traefik/services.yml
}

sync_crowdsec() {
  echo "Setting up crowdsec config on host..."
  ensure_dir /mnt/data/crowdsec/scenarios
  for file in acquis.yaml whitelists.yaml profiles.yaml; do
    copy_file "./swarm/crowdsec/$file" "/mnt/data/crowdsec/$file"
  done
  for file in http-ai-crawler.yaml http-404-persistent.yaml; do
    copy_file "./swarm/crowdsec/scenarios/$file" "/mnt/data/crowdsec/scenarios/$file"
  done
}

sync_glance() {
  echo "Setting up glance config on host..."
  copy_file ./swarm/glance/glance.yml /mnt/data/glance.yml
}

sync_grafana() {
  echo "Setting up grafana config on host..."
  ensure_dir /mnt/data/grafana/provisioning/datasources
  ensure_dir /mnt/data/grafana/provisioning/dashboards
  ensure_dir /mnt/data/grafana/dashboards
  copy_file ./swarm/grafana/grafana.ini /mnt/data/grafana/grafana.ini
  copy_file ./swarm/grafana/provisioning/datasources/prometheus.yml /mnt/data/grafana/provisioning/datasources/prometheus.yml
  copy_file ./swarm/grafana/provisioning/dashboards/default.yml /mnt/data/grafana/provisioning/dashboards/default.yml
  for dash in ./swarm/grafana/dashboards/*.json; do
    [ -f "$dash" ] || continue
    copy_file "$dash" "/mnt/data/grafana/dashboards/$(basename "$dash")"
  done
}

sync_prometheus() {
  echo "Setting up prometheus config on host..."
  ensure_dir /mnt/data/prometheus
  copy_file ./swarm/prometheus/prometheus.yml /mnt/data/prometheus/prometheus.yml
  copy_file ./swarm/prometheus/blackbox.yml /mnt/data/prometheus/blackbox.yml
  if [ -f ./swarm/prometheus/alerts.yml ]; then
    copy_file ./swarm/prometheus/alerts.yml /mnt/data/prometheus/alerts.yml
  fi
}

sync_homeassistant() {
  echo "Setting up homeassistant config on host..."
  copy_file ./swarm/homeassistant/configuration.yaml /mnt/data/config/homeassistant/configuration.yaml
}

sync_mailserver() {
  echo "Setting up mailserver data directories on host..."
  for dir in maildata mailstate config maillogs; do
    ensure_dir "/mnt/data/docker-mailserver/$dir"
  done
  local env_src=./swarm/mailserver/docker-mailserver.env
  local env_dest=/mnt/data/docker-mailserver/docker-mailserver.env
  if [ -f "$env_src" ]; then
    echo "Syncing mailserver env..."
    if [ -n "$SWARM_HOST" ]; then
      run ssh "$SWARM_HOST" "cat > '$env_dest' && chmod 600 '$env_dest'" <"$env_src"
    else
      run cp "$env_src" "$env_dest"
      copy_mode "$env_dest" 600
    fi
  elif [ -n "$SWARM_HOST" ]; then
    if ! ssh "$SWARM_HOST" "test -f '$env_dest'"; then
      echo "Missing $env_src and remote $env_dest." >&2
      echo "Copy swarm/mailserver/docker-mailserver.env.example to swarm/mailserver/docker-mailserver.env and edit it." >&2
      exit 1
    fi
  elif [ ! -f "$env_dest" ]; then
    echo "Missing $env_src and $env_dest." >&2
    exit 1
  fi
}

sync_forgejo() {
  echo "Setting up forgejo data volume on host..."
  ensure_dir /mnt/data/forgejo/data
}

sync_searxng() {
  echo "Setting up searxng config on host..."
  ensure_dir /mnt/data/config/searxng
  copy_file ./swarm/searxng/limiter.toml /mnt/data/config/searxng/limiter.toml
  copy_file ./swarm/searxng/settings.yml /mnt/data/config/searxng/settings.yml
}

sync_weknora() {
  echo "Setting up weknora data directories on host..."
  for dir in weknora_postgres weknora_redis weknora_files; do
    ensure_dir "/mnt/data/$dir"
  done
}

sync_affine() {
  echo "Setting up affine data directories on host..."
  for dir in affine_postgres affine_redis affine_storage affine_config; do
    ensure_dir "/mnt/data/$dir"
  done
}

sync_any() {
  echo "Setting up any-sync config and data directories on host..."
  ensure_dir /mnt/data/any_config/etc
  ensure_dir /mnt/data/any_config/docker-generateconfig/etc
  ensure_dir /mnt/data/any_config/garage
  for dir in mongo-1 redis garage docker-generateconfig anytype-cli anytype-cli-config \
    anytype-web anytype-web-state anytype-web-uploads; do
    ensure_dir "/mnt/data/any_storage/$dir"
  done
  for role in node-1 node-2 node-3 coordinator filenode consensusnode; do
    ensure_dir "/mnt/data/any_storage/networkStore/any-sync-$role"
  done
  for node in 1 2 3; do
    ensure_dir "/mnt/data/any_storage/any-sync-node-$node"
    ensure_dir "/mnt/data/any_storage/anyStorage/any-sync-node-$node"
  done
  copy_file ./swarm/any/Dockerfile-any-sync-init /mnt/data/any_config/Dockerfile-any-sync-init
  copy_file ./swarm/any/garage.toml /mnt/data/any_config/garage/garage.toml
  for file in init.sh setListenIp.py; do
    copy_file "./swarm/any/docker-generateconfig/$file" "/mnt/data/any_config/docker-generateconfig/$file"
  done
  for file in common.yml coordinator.yml filenode.yml node-1.yml node-2.yml node-3.yml consensusnode.yml aws-credentials.example; do
    copy_file "./swarm/any/docker-generateconfig/etc/$file" "/mnt/data/any_config/docker-generateconfig/etc/$file"
  done
}

case "$TARGET" in
  traefik) sync_traefik ;;
  crowdsec) sync_crowdsec ;;
  glance) sync_glance ;;
  grafana) sync_grafana ;;
  prometheus) sync_prometheus ;;
  homeassistant) sync_homeassistant ;;
  mailserver) sync_mailserver ;;
  forgejo) sync_forgejo ;;
  searxng) sync_searxng ;;
  weknora) sync_weknora ;;
  affine) sync_affine ;;
  any) sync_any ;;
  all)
    sync_traefik
    sync_crowdsec
    sync_glance
    sync_grafana
    sync_prometheus
    sync_homeassistant
    sync_forgejo
    sync_searxng
    sync_weknora
    sync_affine
    sync_any
    ;;
  *)
    echo "Unknown sync target: $TARGET" >&2
    exit 2
    ;;
esac
