# AGENTS.md

## Purpose
- This repository is primarily infrastructure-as-code for Docker Swarm on Proxmox LXCs, with Ansible provisioning and historical Kubernetes/Helm material.
- There is also a small Python Flask service in `webhook/` and a Streamlit app in `src/`.
- Prefer narrow, low-risk edits. Many files are deployment manifests where a small typo can break production behavior.

## Agent Priorities
- Preserve the existing structure and conventions of the file you are editing.
- Favor minimal diffs over broad refactors.
- Do not rotate secrets, change domains, or alter deployment targets unless the task explicitly requires it.
- Treat `archive/` as historical unless the task explicitly mentions it.
- When changing runtime configuration, update only the active path (`swarm/`, `ansible/`, `cluster/`, `webhook/`, `src/`) relevant to the request. Retired files live under `archive/`.

## Rule Files
- No `.cursor/rules/` directory was found.
- No `.cursorrules` file was found.
- No `.github/copilot-instructions.md` file was found.
- This file therefore acts as the main agent guidance for the repository.

## Repository Areas
- `makefile`: top-level operator commands for Swarm deploy, config sync and validation.
- `swarm/`: active Docker Swarm stacks, environment-driven labels, and Traefik config (standalone Grafana/Prometheus, Swarmpit, Swarmprom and registry stacks are archived).
- `swarm/env/`: per-environment env examples (`common`, `dev`, `prod`); real `.env` files are gitignored.
- `cluster/`: Kubernetes manifests and the canonical `coder-chart`; historical cluster artifacts are archived.
- `ansible/`: playbooks and RKE2 automation; `ansible/Playbooks/` holds the Proxmox LXC bootstrap/Pi-hole playbooks and `ansible/inventory/` the dev/prod inventories.
- `webhook/`: Poetry-managed Flask app with pytest tests.
- `src/`: Streamlit app and Python requirements.
- `scripts/`: provisioning/config-sync scripts (`create-lxc-proxmox.sh`, `create-k8s-proxmox.sh`, `sync-config.sh`, `backup.sh`, `restore.sh`) and `scripts/check/` validation scripts.
- `docs/`: architecture overview — `architecture.html` (presentation page, hosted at `https://furyhawk.github.io/cloudy/architecture.html`), `index.html` (docs landing page), and `architecture.md` (Mermaid source). GitHub Pages serves `/docs` from `main`.
- `archive/`: historical Compose, Swarm, Ansible and cluster material; see `archive/README.md`.

## Build Commands
- Repository checks (no Docker/SSH): `make check` (runs `make lint` + `make validate` + secret scan)
- Fast focused checks: `python3 scripts/check/validate-traefik-config.py`, `python3 scripts/check/check-env-contract.py`, `python3 scripts/check/check-swarm-conventions.py`
- Preflight audit: `make preflight`
- Local Streamlit app only: `streamlit run src/app.py`
- Local webhook app only: `cd webhook && poetry run python http_server.py`
- Swarm core deploy: `make deploy-core`
- Swarm app deploy: `make deploy-apps`
- Swarm services deploy: `make deploy-services`
- Proxmox LXC provision (dev): `PVE_HOST=root@dc10.lan ./scripts/create-lxc-proxmox.sh --dev`
- Proxmox LXC upgrade (Debian 12→13, in place): `PVE_HOST=root@<pve> ./scripts/create-lxc-proxmox.sh --upgrade <profile>`
- Proxmox LXC bootstrap: `make bootstrap ENV=dev`
- Proxmox Pi-hole DNS config: `make pihole ENV=dev`
- Proxmox stack deploy: `make deploy-stack ENV=dev STACK=<stack> SWARM_HOST=root@192.168.50.241` (or `DOCKER_CONTEXT=cloudy-dev` when a local Docker CLI is available)
- Swarm stack update/maintenance: `make update-stack`, `make validate-stack`, `make status`, `make logs`, `make update-service`, `make rollback-service`, `make scale-service`, `make remove-stack`, `make deploy-all` (all honor `SWARM_HOST` and `ENV`)
- Config sync helper: `SWARM_HOST=root@<manager> ./scripts/sync-config.sh traefik|crowdsec|grafana|prometheus|homeassistant|mailserver|glance|forgejo|searxng`
- Backup/restore: `./scripts/backup.sh --dry-run` and `./scripts/restore.sh <archive> --verify`
- Ansible RKE2 cluster bootstrap: `cd ansible/rke2 && ansible-playbook site.yaml -i inventory/hosts.ini --key-file ~/.ssh/id_rsa -K`

## Fast Debug Workflow
- Use this order for quicker triage: identify failing unit -> inspect recent logs -> verify rendered config -> apply smallest restart.
- Find suspect Swarm services quickly: `docker service ls`
- Inspect service state and recent task failures: `docker service ps <service> --no-trunc`
- Tail recent service logs with timestamps: `docker service logs --since 10m <service>`
- Follow logs live during a rollout: `docker service logs -f <service>`
- Restart only one service after config changes: `docker service update --force <service>`
- Confirm service converged after update: `docker service ps <service>`
- Validate stack syntax and env interpolation before deploy: `make validate-stack STACK=<stack> ENV=<env>` (or `docker compose -f swarm/<stack>.yml config` with the env loaded)
- Render a Swarm stack file locally for sanity checks: `docker compose -f swarm/<stack>.yml config`
- For SearXNG specifically, runtime config is host-mounted at `/mnt/data/config/searxng`; repo edits in `swarm/searxng/` require syncing to host path before restart.
- For Traefik/router issues, verify labels and entrypoints first, then check `traefik` service logs before changing domains or ports.
- Prefer `--since 5m` or `--since 10m` during incident response to avoid scanning stale logs.

## Lint And Validation Commands
- Primary repo gate: `make check` (also runs in `.github/workflows/ci.yml`).
- `yamllint .` (config `.yamllint`); `ruff check webhook src`; `shellcheck -x` on `scripts/` and kept Ansible helper scripts.
- Traefik file-provider validation: `python3 scripts/check/validate-traefik-config.py` (entrypoints/resolvers/middleware references, dev config guard).
- Env contract: `python3 scripts/check/check-env-contract.py` (required vars must be documented in `swarm/env/*.example`; secret fallbacks fail).
- Swarm stack conventions: `python3 scripts/check/check-swarm-conventions.py` (update policy, no `container_name`, label typos, image tags).
- Stack render/or parse: `bash scripts/check/validate-all-stacks.sh` (uses `docker compose config` when available, otherwise YAML parse).
- Secret scan: `bash scripts/check/check-secrets.sh` (CI also runs gitleaks).
- Helm chart render/lint: `helm template test-release cluster/coder-chart` and `helm lint cluster/coder-chart`.
- Ansible syntax check: `ansible-playbook --syntax-check <playbook> -i <inventory>`; `ansible.cfg` lives under `ansible/` and `ansible/rke2/`.
- Python webhook tests: `pytest -q webhook/tests`; `ruff check webhook src`.

## Test Commands
- Main automated checks: `make check` (also run by GitHub Actions).
- Python tests: `pytest -q webhook/tests` (covers the webhook health endpoint and POST handler).
- Helm chart test hook exists for `cluster/coder-chart`; after install, run: `helm test <release-name>`.
- Live smoke checks remain operational commands documented in `.github/skills/cloudy-swarm/SKILL.md`; legacy smoke scripts are archived.

## Running A Single Test
- Python: `pytest -q webhook/tests/test_http_server.py::test_healthz`.
- Traefik config: `python3 scripts/check/validate-traefik-config.py swarm/traefik/services.yml`.
- Env contract: `python3 scripts/check/check-env-contract.py`.
- Stack conventions: `python3 scripts/check/check-swarm-conventions.py swarm/apps.yml`.
- Helm: `helm lint cluster/coder-chart` or `helm template test-release cluster/coder-chart`.
- Ansible: `ansible-playbook --syntax-check ansible/Playbooks/proxmox-lxc.yml -i ansible/inventory/dev.yml`.

## Working Safely With Config
- Many YAML files interpolate env vars like `${DOMAINNAME}`, `${POSTGRES_PASSWORD}`, or `${VAR?Variable not set}`.
- Preserve existing variable names exactly; accidental renames will break deployments.
- Prefer existing anchors and aliases, such as `x-environment` blocks, over duplicating env declarations.
- Preserve quoting style when editing Traefik labels or shell-sensitive strings.
- Be careful with `$` escaping inside labels and regex replacements.
- Avoid changing published ports, hostnames, or Traefik router rules unless explicitly requested.

## Swarm Stack Conventions
- Active stacks must include `x-swarm-update`/`deploy.update_config` and rollback policy.
- Do not use `container_name` in Swarm services.
- Exposed services need `traefik.enable=true` and `traefik.constraint-label=traefik-public`; keep router labels in the established order.
- Pin image tags/digests where practical; the convention checker warns about intentional floating tags.
- Use required env interpolation (`${VAR:?message}`) for secrets; never use secret fallbacks or put secrets in stack files.
- Use `tasks.<service>` DNS names for cross-service hosts (Swarm VIP/IPVS is broken in unprivileged LXCs).

## Code Style: General
- Match the local style of the file you touch rather than imposing a new formatter.
- Keep YAML keys, Helm templates, and Ansible tasks visually aligned and easy to scan.
- Prefer small, direct changes over restructuring files.
- Keep comments only when they explain a non-obvious operational constraint.
- Reuse existing naming patterns like `api_server`, `postgres_db`, `streamlit-fin`, and `deploy-core`.
- Preserve file-specific indentation conventions: YAML uses spaces, Make uses tabs for recipe lines, shell scripts use the existing shell style.

## Imports
- In Python, keep imports at the top of the file.
- Prefer standard library imports first, then third-party imports.
- Avoid unused imports.
- Follow the existing concise import style unless you are already refactoring the file for readability.
- When touching `webhook/http_server.py` or `src/app.py`, it is acceptable to improve import ordering if part of a necessary edit.

## Formatting
- YAML: two-space indentation, no tab characters.
- Helm templates: preserve current whitespace trimming markers like `{{-` and `-}}`.
- Python: use four-space indentation even though some existing files are inconsistent.
- Shell: keep `set -e` or `set -ev` when present; do not remove safety flags casually.
- Markdown: keep bullets short and operational.
- Do not introduce large-scale formatting churn in files that are otherwise working.

## Types And Data Shapes
- Python code in this repo is lightly typed today; there is no mypy configuration.
- Add type hints when they clarify new or changed Python logic, but do not force a repo-wide typing conversion.
- For YAML, respect the existing scalar style and only quote when interpolation, special characters, or parser ambiguity require it.
- Keep environment values as strings unless the target format clearly expects booleans or integers.
- In Helm values and templates, preserve the expected shape of objects and lists; changing key structure is usually a breaking change.

## Naming Conventions
- Swarm service names commonly use snake_case or hyphenated names already established in the file; follow the surrounding pattern.
- Ansible task names should be descriptive imperative phrases.
- Kubernetes resource names should stay lowercase and DNS-safe.
- Python function names should be `snake_case`.
- Python constants and environment variable names should be uppercase.
- Keep public-facing hostnames and router names consistent with nearby services.

## Error Handling
- Do not swallow errors silently in new Python code.
- Avoid bare `except:`; catch specific exceptions where practical.
- Return clear HTTP responses in Flask handlers.
- In shell scripts, prefer failing fast over ignoring command failures.
- In Ansible, use `register`, `when`, and `changed_when` intentionally; do not mark tasks changed without a reason.
- In deployment config, prefer explicit required vars like `${VAR?Variable not set}` for critical settings.

## Python-Specific Notes
- `webhook/http_server.py` exposes an app factory (`create_app`), `/healthz`, JSON responses and tests in `webhook/tests/`.
- `src/app.py` handles data-fetch failures without an undefined dataframe; preserve the Streamlit entrypoint.
- Preserve current runtime entrypoints unless the task explicitly changes startup behavior.

## Ansible-Specific Notes
- Prefer fully qualified module names such as `ansible.builtin.command` where the surrounding file already uses them.
- Keep playbooks idempotent where possible.
- Avoid unnecessary `shell` usage when `command`, `template`, `copy`, or dedicated modules work.
- Respect existing inventory and variable layout under `ansible/rke2/inventory/`.
- Be cautious with `become_user`, `changed_when`, and cluster bootstrap sequencing.

## Helm And Kubernetes Notes
- Render Helm templates locally before making broad chart changes.
- Preserve helper usage like `include`, `toYaml`, `nindent`, and existing label helpers.
- Avoid renaming values keys unless you also update every template consumer.
- Maintain probe, volume, and securityContext structure unless there is a concrete reason to change them.
- For plain manifests, keep apiVersion, kind, metadata, and spec ordering consistent with nearby files.

## Docker And Traefik Notes
- Production Swarm runs on Proxmox LXCs `cloudy-prod-01` (`192.168.50.250`, manager + legacy `192.168.50.220` alias) and `cloudy-prod-02` (`192.168.50.251`) on `dc00`; old `cloudy.local` LXC 906 is stopped for rollback.
- Swarm VIP/IPVS fails in unprivileged Proxmox LXCs (`operation not permitted`), so use `tasks.<service>` DNS names for container-to-container hosts (never single-label service names); see `swarm/env/prod.env` and `.github/skills/cloudy-swarm/SKILL.md`.
- LXC containers must not have a DNS search domain: public `*.furyhawk.lol` wildcard DNS hijacks single-label lookups when a search domain is set.
- Traefik labels are heavily used and are sensitive to quoting and interpolation.
- Keep router, middleware, and service label names consistent across related files.
- Prefer extending shared env blocks and shared network definitions over one-off duplication.
- Be careful with `host-gateway`, mounted Docker sockets, and certificate storage paths.
- Do not commit real secrets into swarm, cluster, Ansible or manifest files; examples must use `replace-me`/`change-me` placeholders only.
- `swarm/traefik/services.yml` is only for LAN hosts outside Swarm; Swarm-hosted routes belong in stack labels.
- Converting a Docker Compose file into a deployable stack: follow `.github/skills/compose-to-swarm/SKILL.md` and register the stack in the validation scripts, makefile, sync-config, and env examples.

## When Unsure
- Validate the smallest affected surface first.
- Prefer commands that only render or syntax-check before commands that deploy.
- If a task spans multiple deployment systems, confirm which path is active before editing all of them.
- Document assumptions in the final response if the repo does not provide a definitive source of truth.
