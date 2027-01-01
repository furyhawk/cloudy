#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

python3 - <<'PY'
from __future__ import annotations

import re
import sys
from pathlib import Path

root = Path('.')
active = [
    'swarm/core.yml', 'swarm/crowdsec.yml', 'swarm/services.yml',
    'swarm/authentik.yml', 'swarm/apps.yml', 'swarm/nextcloud.yml',
    'swarm/docmost.yml', 'swarm/emqx.yml', 'swarm/forgejo.yml',
    'swarm/homeassistant.yml', 'swarm/nodepad.yml', 'swarm/openwebui.yml',
    'swarm/portainer.yml', 'swarm/searxng.yml', 'swarm/secondary.yml',
    'swarm/wekan.yml', 'swarm/cinder.yml', 'swarm/weknora.yml',
    'swarm/affine.yml', 'swarm/any.yml', 'swarm/prometheus-grafana.yml',
    'swarm/traefik/services.yml',
]
errors: list[str] = []
warnings: list[str] = []
for name in active:
    path = root / name
    if not path.exists():
        errors.append(f'missing active config: {name}')
        continue
    text = path.read_text(encoding='utf-8')
    if '192.168.50.220' in text:
        errors.append(f'{name}: references legacy edge IP 192.168.50.220')
    if any('LOCALDOMAIN' in line and not line.strip().startswith('#') for line in text.splitlines()):
        warnings.append(f'{name}: still references LOCALDOMAIN')
for path in sorted((root / 'swarm/env').glob('*.env')):
    mode = path.stat().st_mode & 0o777
    if mode & 0o077:
        warnings.append(f'{path}: permissions are {oct(mode)}; expected 0600')
for path in (root / 'swarm/env').glob('*.env.example'):
    text = path.read_text(encoding='utf-8')
    if re.search(r'^[A-Z0-9_]*(PASSWORD|SECRET|TOKEN|KEY)\s*=\s*(admin|password|123456|asecret|ultrasecretkey)\s*$', text, re.M):
        errors.append(f'{path}: contains a placeholder secret that looks like a real default')
for line in warnings:
    print(f'WARNING: {line}')
for line in errors:
    print(f'ERROR: {line}', file=sys.stderr)
raise SystemExit(1 if errors else 0)
PY
