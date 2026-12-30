#!/usr/bin/env bash
# Republish Docker Swarm service endpoints whose embedded DNS records went
# missing after a node left/rejoined Swarm (workaround for moby/moby#53141).
#
# Runs on a Swarm manager. For each locally reachable overlay network it probes
# `tasks.<service>` through that network's embedded DNS (127.0.0.11) from a
# running container's network namespace and force-updates services that resolve
# fewer addresses than they have running tasks.
set -euo pipefail

LOG_PREFIX='repair-swarm-dns'
DRY_RUN="${DRY_RUN:-0}"
UPDATE_TIMEOUT="${UPDATE_TIMEOUT:-300}"

log() {
  printf '%s %s\n' "$LOG_PREFIX" "$*"
}

die() {
  printf '%s ERROR: %s\n' "$LOG_PREFIX" "$*" >&2
  exit 1
}

command -v docker >/dev/null 2>&1 || die 'docker CLI not found'

if [ "$(docker info --format '{{.Swarm.LocalNodeState}}' 2>/dev/null || true)" != 'active' ]; then
  log 'Swarm is not active on this node; skipping'
  exit 0
fi

if [ "$(docker info --format '{{.Swarm.ControlAvailable}}' 2>/dev/null || true)" != 'true' ]; then
  log 'this node is not a Swarm manager; skipping'
  exit 0
fi

for tool in dig nsenter flock timeout; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found (install dnsutils and util-linux)"
done

exec 9>/run/repair-swarm-dns.lock
if ! flock -n 9; then
  log 'another repair run is in progress; skipping'
  exit 0
fi

declare -A overlay_name_by_id=()
declare -A overlay_id_by_name=()
while IFS=' ' read -r net_id net_name; do
  [ -n "$net_id" ] || continue
  overlay_name_by_id["$net_id"]="$net_name"
  overlay_id_by_name["$net_name"]="$net_id"
done < <(docker network ls --no-trunc --filter driver=overlay --filter scope=swarm --format '{{.ID}} {{.Name}}')

if [ "${#overlay_name_by_id[@]}" -eq 0 ]; then
  log 'no Swarm overlay networks found; nothing to check'
  exit 0
fi

# One local container per overlay network is enough to query its embedded DNS.
declare -A probe_pid=()
while IFS= read -r cid; do
  [ -n "$cid" ] || continue
  info="$(docker inspect --format '{{.State.Pid}}|{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' "$cid" 2>/dev/null || true)"
  pid="${info%%|*}"
  nets="${info#*|}"
  case "$pid" in
    ''|0) continue ;;
  esac
  for net_name in $nets; do
    if [ -n "${overlay_id_by_name[$net_name]+x}" ] && [ -z "${probe_pid[$net_name]+x}" ]; then
      probe_pid["$net_name"]="$pid"
    fi
  done
done < <(docker ps -q)

if [ "${#probe_pid[@]}" -eq 0 ]; then
  log 'no local probe containers on Swarm overlay networks; skipping'
  exit 0
fi

resolve_count() {
  local pid="$1" name="$2"
  nsenter -t "$pid" -n dig +short +time=2 +tries=1 @127.0.0.11 "$name" A 2>/dev/null \
    | grep -cE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || true
}

declare -A affected=()
while IFS= read -r svc; do
  [ -n "$svc" ] || continue
  expected="$(docker service ps --filter desired-state=running --format '{{.CurrentState}}' "$svc" 2>/dev/null \
    | grep -c '^Running ' || true)"
  [ "$expected" -gt 0 ] || continue
  net_ids="$(docker service inspect --format '{{range .Spec.TaskTemplate.Networks}}{{.Target}} {{end}}' "$svc" 2>/dev/null || true)"
  for net_id in $net_ids; do
    net_name="${overlay_name_by_id[$net_id]:-}"
    [ -n "$net_name" ] || continue
    pid="${probe_pid[$net_name]:-}"
    [ -n "$pid" ] || continue
    actual="$(resolve_count "$pid" "tasks.${svc}")"
    if [ "$actual" -lt "$expected" ]; then
      # Re-check once so a transient DNS timeout never triggers an update.
      sleep 1
      actual="$(resolve_count "$pid" "tasks.${svc}")"
    fi
    if [ "$actual" -lt "$expected" ]; then
      affected["$svc"]="${expected} running task(s), ${actual} A record(s) for tasks.${svc} via ${net_name}"
      break
    fi
  done
done < <(docker service ls --format '{{.Name}}' | sort)

if [ "${#affected[@]}" -eq 0 ]; then
  log 'all Swarm service DNS records are present'
  exit 0
fi

log "missing DNS records detected for ${#affected[@]} service(s):"
while IFS= read -r svc; do
  log "  ${svc}: ${affected[$svc]}"
done < <(printf '%s\n' "${!affected[@]}" | sort)

if [ "$DRY_RUN" = '1' ]; then
  log 'dry run enabled; no services updated'
  exit 0
fi

status=0
while IFS= read -r svc; do
  log "republishing endpoints for ${svc}"
  if ! timeout "$UPDATE_TIMEOUT" docker service update --force --quiet "$svc" >/dev/null; then
    log "ERROR: docker service update --force ${svc} failed"
    status=1
  fi
done < <(printf '%s\n' "${!affected[@]}" | sort)

exit "$status"
