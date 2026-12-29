#!/usr/bin/env python3
"""Validate the hand-written Traefik dynamic configuration.

Checks are intentionally dependency-light (PyYAML only) so they can run in CI
and locally without Docker. When a Docker CLI with the Traefik image is
available, CI additionally loads the config into Traefik itself.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Any

import yaml

ROOT = Path(__file__).resolve().parents[2]
CORE_FILE = ROOT / "swarm/core.yml"
DEFAULT_FILES = [
    ROOT / "swarm/traefik/services.yml",
    ROOT / "swarm/traefik/dev_services.yml",
]


def load_yaml(path: Path) -> Any:
    with path.open(encoding="utf-8") as handle:
        return yaml.safe_load(handle) or {}


def static_traefik_contract() -> tuple[set[str], set[str]]:
    core = load_yaml(CORE_FILE)
    command = core.get("services", {}).get("traefik", {}).get("command", [])
    if not isinstance(command, list):
        raise SystemExit(f"{CORE_FILE}: traefik command is not a list")
    entrypoints = set()
    resolvers = set()
    for item in command:
        if not isinstance(item, str):
            continue
        match = re.match(r"--entrypoints\.([A-Za-z0-9_-]+)\.address=", item)
        if match:
            entrypoints.add(match.group(1))
        match = re.match(r"--certificatesresolvers\.([A-Za-z0-9_-]+)\.", item)
        if match:
            resolvers.add(match.group(1))
    if not entrypoints or not resolvers:
        raise SystemExit(
            f"{CORE_FILE}: could not parse entrypoints/certificate resolvers"
        )
    return entrypoints, resolvers


def validate_file(
    path: Path, entrypoints: set[str], resolvers: set[str]
) -> list[str]:
    errors: list[str] = []
    if not path.exists():
        return [f"{path}: file does not exist"]

    data = load_yaml(path)
    if not data:
        print(f"{path}: empty dynamic config")
        return errors
    if not isinstance(data, dict):
        return [f"{path}: top-level document must be a mapping"]

    is_dev = path.name == "dev_services.yml"

    for protocol in ("http", "tcp"):
        section = data.get(protocol) or {}
        if not isinstance(section, dict):
            errors.append(f"{path}: {protocol} section must be a mapping")
            continue

        routers = section.get("routers") or {}
        services = section.get("services") or {}
        middlewares = section.get("middlewares") or {}

        for router_name, router in routers.items():
            if not isinstance(router, dict):
                errors.append(f"{path}: {protocol}.routers.{router_name} is not a mapping")
                continue

            parts = router.get("entryPoints") or []
            if isinstance(parts, str):
                parts = [parts]
            for entrypoint in parts:
                if entrypoint not in entrypoints:
                    errors.append(
                        f"{path}: {protocol}.routers.{router_name} uses unknown "
                        f"entryPoint {entrypoint!r}"
                    )

            for middleware in router.get("middlewares") or []:
                base = middleware.split("@", 1)[0]
                provider = middleware.split("@", 1)[1] if "@" in middleware else "file"
                if is_dev and provider == "swarm":
                    continue
                if provider == "file" and protocol == "http":
                    if base not in middlewares:
                        errors.append(
                            f"{path}: {protocol}.routers.{router_name} references "
                            f"missing middleware {middleware!r}"
                        )
                elif provider not in {"swarm", "internal", "file"}:
                    errors.append(
                        f"{path}: {protocol}.routers.{router_name} references "
                        f"unknown middleware provider {middleware!r}"
                    )

            service_ref = router.get("service")
            if not service_ref:
                errors.append(f"{path}: {protocol}.routers.{router_name} has no service")
            else:
                base = service_ref.split("@", 1)[0]
                provider = service_ref.split("@", 1)[1] if "@" in service_ref else "file"
                if provider == "file" and base not in services:
                    errors.append(
                        f"{path}: {protocol}.routers.{router_name} references "
                        f"missing service {service_ref!r}"
                    )
                elif provider not in {"swarm", "internal", "file"}:
                    errors.append(
                        f"{path}: {protocol}.routers.{router_name} references "
                        f"unknown service provider {service_ref!r}"
                    )

            tls = router.get("tls")
            if isinstance(tls, dict):
                resolver = tls.get("certResolver")
                if resolver and resolver not in resolvers:
                    errors.append(
                        f"{path}: {protocol}.routers.{router_name} uses unknown "
                        f"certResolver {resolver!r}"
                    )
                if is_dev and resolver:
                    errors.append(
                        f"{path}: dev dynamic config must not request certificates "
                        f"(router {router_name} uses certResolver {resolver!r})"
                    )

        for service_name, service in services.items():
            if not isinstance(service, dict):
                errors.append(f"{path}: {protocol}.services.{service_name} is not a mapping")
                continue
            if protocol == "http":
                load_balancer = service.get("loadBalancer") or {}
                servers = load_balancer.get("servers") or []
                if not servers:
                    errors.append(
                        f"{path}: http.services.{service_name} has no loadBalancer.servers"
                    )
                for server in servers:
                    if not isinstance(server, dict) or not (
                        server.get("url") or server.get("address")
                    ):
                        errors.append(
                            f"{path}: http.services.{service_name} has an invalid server entry"
                        )
            if is_dev and component_requests_cert(service):
                errors.append(
                    f"{path}: dev dynamic config must not contain certificate configuration "
                    f"({protocol}.services.{service_name})"
                )

    print(
        f"{path}: {count_routers(data)} routers/services validated"
    )
    return errors


def component_requests_cert(component: dict[str, Any]) -> bool:
    def walk(value: Any) -> bool:
        if isinstance(value, dict):
            if "certResolver" in value:
                return True
            return any(walk(v) for v in value.values())
        if isinstance(value, list):
            return any(walk(v) for v in value)
        return False

    return walk(component)


def count_routers(data: dict[str, Any]) -> int:
    total = 0
    for protocol in ("http", "tcp"):
        section = data.get(protocol) or {}
        if isinstance(section, dict):
            total += len(section.get("routers") or {})
    return total


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="*", type=Path, default=DEFAULT_FILES)
    args = parser.parse_args()

    entrypoints, resolvers = static_traefik_contract()
    errors: list[str] = []
    for path in args.files:
        resolved = path if path.is_absolute() else ROOT / path
        errors.extend(validate_file(resolved, entrypoints, resolvers))

    if errors:
        print("\n".join(f"ERROR: {error}" for error in errors), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
