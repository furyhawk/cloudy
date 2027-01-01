#!/usr/bin/env python3
"""Check that active Swarm stacks document their required environment variables.

The environment example files under swarm/env/ are the contract for operators.
This check catches new required variables, stale placeholder secrets and
secret-like defaults before a stack is deployed.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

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

VAR_RE = re.compile(r"(?<!\$)\$\{(?P<name>[A-Za-z_][A-Za-z0-9_]*)(?P<mod>[:?\-][^}]*)?\}")
SECRET_NAME_RE = re.compile(
    r"(?:PASSWORD|PASSWD|SECRET|TOKEN|API_KEY|ACCESS_KEY|PRIVATE_KEY|JWT|ADMIN_PASSWORD)$",
    re.IGNORECASE,
)
ALLOWED_FALLBACKS = {
    "",
    "replace-me",
    "change-me",
    "you@example.com",
    "example",
    "admin",
}


def documented_variables() -> set[str]:
    documented: set[str] = set()
    for path in sorted((ROOT / "swarm/env").glob("*.example")):
        for raw in path.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            name = line.removeprefix("export ").split("=", 1)[0].strip()
            if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
                documented.add(name)
    return documented


def iter_code_lines(path: Path):
    for line_number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        stripped = raw.strip()
        if stripped.startswith("#"):
            continue
        yield line_number, raw


def check_stack(path: Path, documented: set[str]) -> tuple[list[str], list[str]]:
    errors: list[str] = []
    warnings: list[str] = []
    required: dict[str, list[int]] = {}
    defaulted: dict[str, list[int]] = {}

    for line_number, line in iter_code_lines(path):
        for match in VAR_RE.finditer(line):
            name = match.group("name")
            modifier = match.group("mod") or ""
            has_default = modifier.startswith((":-", "-"))
            target = defaulted if has_default else required
            target.setdefault(name, []).append(line_number)

            if has_default and SECRET_NAME_RE.search(name):
                value = modifier[2:] if modifier.startswith(":-") else modifier[1:]
                value = value.strip().strip("'\"")
                if value not in ALLOWED_FALLBACKS and not value.startswith("$"):
                    errors.append(
                        f"{path.relative_to(ROOT)}:{line_number}: secret-like default "
                        f"for {name} is not allowed (give it a required value or "
                        f"document a real placeholder in swarm/env/*.example)"
                    )

    for name, lines in sorted(required.items()):
        if name not in documented:
            errors.append(
                f"{path.relative_to(ROOT)}:{lines[0]}: required variable {name} "
                f"is not documented in swarm/env/*.example"
            )
    for name, lines in sorted(defaulted.items()):
        if name not in documented:
            warnings.append(
                f"{path.relative_to(ROOT)}:{lines[0]}: optional variable {name} "
                f"is not documented in swarm/env/*.example"
            )
    return errors, warnings


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--strict-warnings",
        action="store_true",
        help="fail on undocumented optional variables as well",
    )
    args = parser.parse_args()

    documented = documented_variables()
    errors: list[str] = []
    warnings: list[str] = []
    for relative in ACTIVE_STACK_FILES:
        path = ROOT / relative
        if not path.exists():
            errors.append(f"missing active stack file: {relative}")
            continue
        stack_errors, stack_warnings = check_stack(path, documented)
        errors.extend(stack_errors)
        warnings.extend(stack_warnings)

    for warning in warnings:
        print(f"WARNING: {warning}")
    if errors:
        print("\n".join(f"ERROR: {error}" for error in errors), file=sys.stderr)
        return 1
    if args.strict_warnings and warnings:
        return 1
    print(
        f"env contract OK ({len(ACTIVE_STACK_FILES)} active stacks, "
        f"{len(documented)} documented vars)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
