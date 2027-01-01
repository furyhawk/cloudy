#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

active_stacks=(
  core crowdsec services authentik apps nextcloud docmost emqx forgejo
  homeassistant nodepad openwebui portainer searxng secondary wekan cinder
  weknora affine any
)
active_files=()
for stack in "${active_stacks[@]}"; do
  active_files+=("swarm/${stack}.yml")
done
active_files+=("swarm/prometheus-grafana.yml")

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  echo "docker compose not available; skipping container render checks."
  python3 - <<'PY'
from pathlib import Path
import sys
import yaml

root = Path('.')
files = [
    'swarm/core.yml', 'swarm/crowdsec.yml', 'swarm/services.yml',
    'swarm/authentik.yml', 'swarm/apps.yml', 'swarm/nextcloud.yml',
    'swarm/docmost.yml', 'swarm/emqx.yml', 'swarm/forgejo.yml',
    'swarm/homeassistant.yml', 'swarm/nodepad.yml', 'swarm/openwebui.yml',
    'swarm/portainer.yml', 'swarm/searxng.yml', 'swarm/secondary.yml',
    'swarm/wekan.yml', 'swarm/cinder.yml', 'swarm/weknora.yml',
    'swarm/affine.yml', 'swarm/any.yml', 'swarm/prometheus-grafana.yml',
]
failed = False
for name in files:
    try:
        yaml.safe_load((root / name).read_text())
    except Exception as exc:  # noqa: BLE001
        print(f'ERROR: {name}: {exc}', file=sys.stderr)
        failed = True
if failed:
    raise SystemExit(1)
print(f'YAML parse OK for {len(files)} active stacks')
PY
  exit 0
fi

set -a
for env_file in swarm/env/common.env.example swarm/env/prod.env.example; do
  # shellcheck disable=SC1090
  . "$env_file"
done
set +a

for file in "${active_files[@]}"; do
  docker compose -f "$file" config >/dev/null
  echo "stack render OK: $file"
done
