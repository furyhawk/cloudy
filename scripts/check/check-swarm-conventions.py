#!/usr/bin/env python3
"""Check active Swarm stack conventions that are safe to enforce mechanically."""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parents[2]

ACTIVE_STACK_FILES = [
    "swarm/core.yml",
    "swarm/crowdsec.yml",
    "swarm/services.yml",
    "swarm/authentik.yml",
    "swarm/apps.yml",
    "swarm/nextcloud.yml",
    "swarm/docmost.yml",
    "swarm/emqx.yml",
    "swarm/forgejo.yml",
    "swarm/homeassistant.yml",
    "swarm/nodepad.yml",
    "swarm/openwebui.yml",
    "swarm/portainer.yml",
    "swarm/searxng.yml",
    "swarm/secondary.yml",
    "swarm/wekan.yml",
    "swarm/cinder.yml",
    "swarm/weknora.yml",
    "swarm/affine.yml",
    "swarm/any.yml",
    "swarm/prometheus-grafana.yml",
]

# Images intentionally kept on a floating tag for upstream-followed services.
# Keep this list small and review it with each dependency update.
FLOATING_IMAGE_ALLOWLIST = {
    "furyhawk/whisper-web",
    "wettyoss/wetty",
    "furyhawk/linx-server-anime",
    "glanceapp/glance",
    "shizunge/gantry",
    "adguard/adguardhome",
    "adminer",
    "amir20/dozzle",
    "chromadb/chroma",
    "crazymax/swarm-cronjob",
    "docker.io/furyhawk/cinder",
    "docker.io/searxng/searxng",
    "docmost/docmost",
    "emqx/mqttx-web",
    "emqx",
    "fbonalair/traefik-crowdsec-bouncer",
    "furyhawk/beyondallinfo",
    "furyhawk/listen",
    "furyhawk/llama3toolsfin",
    "furyhawk/osrm-backend",
    "furyhawk/stockbot-on-groq",
    "ghcr.io/danny-avila/librechat-rag-api-dev",
    "ghcr.io/danny-avila/librechat-dev",
    "ghcr.io/home-assistant/home-assistant",
    "ghcr.io/wekan/wekan",
    "grafana/grafana",
    "jellyfin/jellyfin",
    "lscr.io/linuxserver/socket-proxy",
    "ollama/ollama",
    "prom/blackbox-exporter",
    "prom/node-exporter",
    "prom/prometheus",
    "rustfs/rustfs",
    "traefik/whoami",
    "ghcr.io/meshtastic/web",
    "ghcr.io/open-webui/open-webui",
}


def image_repo(image: str) -> str:
    name = image.split("@", 1)[0]
    last = name.rsplit("/", 1)[-1]
    if ":" in last:
        name = name[: name.rfind(":")]
    return name


def image_tag(image: str) -> str | None:
    if "@sha256:" in image:
        return None
    name = image.rsplit("/", 1)[-1]
    if ":" not in name:
        return None
    return name.split(":", 1)[1]


def labels_for(service: dict[str, Any]) -> list[str]:
    labels = (service.get("deploy") or {}).get("labels") or []
    if isinstance(labels, dict):
        return [f"{key}={value}" for key, value in labels.items()]
    return [str(label) for label in labels]


def check_stack(path: Path) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    except yaml.YAMLError as exc:
        return [f"{path.relative_to(ROOT)}: invalid YAML: {exc}"], warnings

    services = data.get("services") or {}
    for name, service in services.items():
        if not isinstance(service, dict):
            continue
        prefix = f"{path.relative_to(ROOT)}:{name}"

        if "container_name" in service:
            errors.append(f"{prefix}: container_name is unsupported in Swarm; remove it")

        image = service.get("image")
        if not image:
            continue
        if not isinstance(image, str):
            errors.append(f"{prefix}: image must be a string")
            continue
        repo = image_repo(image)
        tag = image_tag(image)
        if tag is None and "@sha256:" not in image:
            if repo not in FLOATING_IMAGE_ALLOWLIST:
                errors.append(f"{prefix}: image {image!r} has no tag or digest")
        elif tag == "latest" and repo not in FLOATING_IMAGE_ALLOWLIST:
            warnings.append(f"{prefix}: image {image!r} uses the floating latest tag")

        labels = labels_for(service)
        joined = " ".join(labels)
        if re.search(r"\btreafik\.", joined):
            errors.append(f"{prefix}: labels contain a typo (treafik.)")
        if "traefik.enable=true" in joined and "traefik.constraint-label=traefik-public" not in joined:
            errors.append(
                f"{prefix}: exposed service is missing "
                "traefik.constraint-label=traefik-public"
            )

        if "traefik.enable=true" in joined:
            for mount in service.get("volumes") or []:
                if isinstance(mount, str) and "docker.sock" in mount and ":ro" not in mount:
                    warnings.append(f"{prefix}: docker.sock mount is not read-only")

        if not (service.get("deploy") or {}).get("update_config"):
            errors.append(f"{prefix}: missing deploy.update_config/x-swarm-update")

        for mount in service.get("volumes") or []:
            if isinstance(mount, str) and "docker.sock" in mount and ":ro" not in mount:
                warnings.append(f"{prefix}: docker.sock mount is not read-only")

    return errors, warnings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "files", nargs="*", type=Path, help="stack files (default: active stacks)"
    )
    parser.add_argument("--strict-warnings", action="store_true")
    args = parser.parse_args()

    files = args.files or [ROOT / relative for relative in ACTIVE_STACK_FILES]
    errors: list[str] = []
    warnings: list[str] = []
    for path in files:
        resolved = path if path.is_absolute() else ROOT / path
        stack_errors, stack_warnings = check_stack(resolved)
        errors.extend(stack_errors)
        warnings.extend(stack_warnings)

    for warning in warnings:
        print(f"WARNING: {warning}")
    if errors:
        print("\n".join(f"ERROR: {error}" for error in errors), file=sys.stderr)
        return 1
    if args.strict_warnings and warnings:
        return 1
    print(f"swarm conventions OK ({len(files)} stacks)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
