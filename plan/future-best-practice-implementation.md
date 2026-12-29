# Future implementation plan: post-refactor hardening

## Context

The first refactor pass is complete:

- Added repository validation (`make check`, `make preflight`, `scripts/check/*`) and GitHub Actions CI.
- Removed tracked credentials, retired the local-Compose path, and archived legacy Swarm/Ansible/Kubernetes files under `archive/`.
- Normalized and validated `swarm/traefik/services.yml`; added TLS 1.2+/1.3 options and documented the file-provider boundary.
- Hardened active Swarm stacks (Swarm-only Traefik provider, required secrets, auth on Adminer/whoami/Grafana, RustFS credential separation, no `container_name`).
- Added backup/restore scripts, Prometheus alert rules and an Alertmanager example.
- Refactored `makefile` deploy/config-sync targets and the Python apps/tests.
- Updated gitignored `swarm/env/dev.env` and `swarm/env/prod.env` with the new required variables using existing effective values; **no credentials were rotated yet**.

This plan lists the remaining work in priority order. It is intended for future implementation sessions; nothing here should be deployed or rotated without an explicit operator request.

## Guardrails

- Keep live hostnames, router names, backend targets, published ports and env variable names working.
- Do not put real credentials in tracked files; gitignored env files stay `0600`.
- Validate on the dev edge before changing production routing/provider behavior.
- Keep `archive/` historical; add an index entry rather than rewriting retired files.
- Run `make check` before and after each change.

## P0 — Before the next production deploy

### 1. Complete and rotate environment values (when approved)

Current state: `swarm/env/dev.env` and `swarm/env/prod.env` contain the newly required variables using preserved existing values. The following still need intentional operator review/rotation:

- Review non-secret placeholders and values in the active env files, especially:
  - `EMAIL` (used by Let's Encrypt/ACME; check the selected production value)
  - `DOMAIN`, `USERNAME`, `HASHED_PASSWORD`, `ACME_CASERVER`, `ACME_TLSCHALLENGE`, `ACME_DNSCHALLENGE`, `ACME_DNS_PROVIDER`, `NAMECHEAP_API_USER`, `NAMECHEAP_API_KEY`, `NAMECHEAP_SANDBOX`
  - `NEXTCLOUD_TRUSTED_PROXIES`, `PROBE_DNS`, `PROBE_DNS_ALT`
  - `OSRM_MAP_NAME`, `OSRM_GEOFABRIK_PATH` (expand any variable references before deployment; avoid `set -u` issues in ad-hoc scripts)
- Rotate credentials that were ever committed or used as defaults:
  - PostgreSQL demo `pg-secret` credential and `cluster/plane/values.yaml` secret
  - Nextcloud database password (old `db.env`)
  - `ADMIN_PASSWORD` (currently set to the old effective fallback), `SEARXNG_SECRET`, `INIT_SEAFILE_ADMIN_PASSWORD`
  - `LIBRECHAT_POSTGRES_PASSWORD`, `SEMAPHORE_ADMIN_PASSWORD` if those optional stacks are enabled
  - Any `RUSTFS_ACCESS_KEY`/`RUSTFS_SECRET_KEY` that still duplicates Postgres credentials
  - `HASHED_PASSWORD`, `NAMECHEAP_API_KEY`, `GROQ_API_KEY`, `JWT_SECRET`, `AUTHENTIK_SECRET_KEY`, `CROWDSEC_LAPI_KEY`, `CROWDSEC_BOUNCER_KEY`, `SECURITY__JWT_SECRET_KEY`, `DATABASE__PASSWORD`, `POSTGRES_PASSWORD`
- Generate values with `openssl rand -base64 32` / `htpasswd -nbB` and keep file mode `0600`.
- Consider SOPS/age or Docker Swarm secrets for long-term secret storage; start with the top credentials and preserve `*_FILE`/env fallbacks during migration.
- Acceptance: `make check`, `make preflight`, and a dry-run `docker stack config` on the manager succeed with the updated env; no secret appears in tracked files.

### 2. Validate structural changes on the dev edge

Changes requiring a dev deployment before production:

- Traefik provider migration in `swarm/core.yml`: Docker + Swarm providers → Swarm provider only, with `--providers.swarm.constraints=Label(traefik.constraint-label, traefik-public)`.
- Traefik dynamic config changes: TLS options defaults, router rename `traefik-public-https` → `coco_desktop`, access-log header redaction.
- Removed host-published metrics port `8082` (verify Prometheus still reaches `tasks.core_traefik:8082`).
- Auth gates added to Adminer (`adminer.<domain>`/`dbadmin.<domain>`) and `whoami`.
- Grafana now requires `ADMIN_PASSWORD` and has `admin-auth@swarm` middleware.

Steps:
1. Deploy `core`/`dev_services.yml` to the dev edge; confirm every service with `traefik.enable=true` has `traefik.constraint-label=traefik-public` and `traefik.swarm.network=traefik-public`.
2. Call `GET /api/rawdata` (or inspect Traefik logs) and compare router/service/middleware set before and after.
3. Exercise HTTP→HTTPS redirect, CrowdSec middleware, Authentik forward-auth, TLS handshake minimum, and access log redaction.
4. Verify `whoami`/Adminer auth gates and document any client that needs an exception.
5. Only then deploy to prod with operator approval; keep a rollback plan (old core stack/env).

### 3. Activate and test backup/alerting paths

- Wire `scripts/backup.sh` / `scripts/restore.sh` into a scheduled job on the Swarm manager; include logical database dumps and CephFS/PBS snapshot coverage for `/mnt/data`.
- Perform a restore-to-staging test using `scripts/restore.sh <archive> --verify` and document RTO/RPO and restore steps.
- Deploy Alertmanager (service + real receiver secret) using `swarm/prometheus/alertmanager.yml.example`; validate `swarm/prometheus/alerts.yml` with `promtool check config`.
- Confirm alert rules load in Prometheus and send a test notification.
- Note: `/mnt/data` is CephFS (`mp0` has `backup=0`); back it up separately from the CT rootfs.

## P1 — Security and reliability hardening

### 1. Review exposed services and network surfaces

- Audit public routers (no `authentik-fwd`): `dev_machine`, `service_machine`, `xiaozhi_web`, `xiaozhi_ota`, `home_assistant`, `bus_app`, `bus_api`; document the intentional public exposure matrix.
- Decide whether `services.postgres_db:5432` host publish is still required; remove or restrict it after identifying any external clients.
- Verify RustFS separate credentials and decide whether `RUSTFS_UNSAFE_BYPASS_DISK_CHECK` can be disabled after verifying CephFS behavior.
- Review `docker.sock` mounts (`gantry`, `cronjob`, `authentik-server/worker`, `portainer`, `dozzle`, `socket-proxy`); move read/control access behind a constrained socket-proxy where feasible and keep `:ro` where possible.

### 2. Image pinning and dependency freshness

- Replace floating `:latest` / untagged images in active stacks with pinned versions or digests (start with monitoring, SearXNG, RustFS, Docmost, Open WebUI, Portainer, privatebin, Dozzle, OSRM).
- Add Renovate/Dependabot or a scheduled dependency review; keep the allowlist in `scripts/check/check-swarm-conventions.py` small and documented.
- Pin `nodepad:latest` by publishing locally built images to the registry or adding an explicit image-transfer step.

### 3. Operational consistency

- Add logging rotation, resource limits and healthchecks to the remaining active services that lack them (the convention checker currently reports warnings for ~46 services).
- Convert remaining optional stacks (`adguardhome`, `esphome`, `gitea`, `ghost`, `librechat`, `mailserver`, `outline`, `seafile`, `semaphore`, `thelounge`) to the same update/logging/auth conventions.
- Review optional stack behavior changed by the refactor:
  - `swarm/semaphore.yml` now requires `SEMAPHORE_ADMIN_PASSWORD` and still publishes host port `3000`.
  - `swarm/librechat.yml` requires `LIBRECHAT_POSTGRES_PASSWORD`.
  - Optional stacks are not all covered by `check-env-contract.py`; extend checks or document required vars per optional stack.
- Retire the legacy `swarm/.env` fallback after confirming no host workflow depends on it; update `makefile` and docs accordingly.

### 4. Proxmox and platform follow-ups

- Fix Ceph `HEALTH_WARN` / review older daemon key types.
- Evaluate Proxmox HA / spreading prod CTs across hosts; keep `acme.json` single-writer.
- Configure OPNsense DHCP option 6 to the two Pi-holes and migrate DNAT targets from `.220` to `.250`; remove stale DNAT ports.
- Decommission old CT `906` only after soak and successful restore test.

## P2 — Maintainability and tooling follow-ups

- Add a Traefik route snapshot regression test (canonical JSON of domain/entrypoints/middlewares/backend mappings) and run validation against the actual Traefik image in a CI job when Docker is available.
- Add `ansible-lint` profile/config beyond `--syntax-check`, and add Helm chart test/render checks for the canonical `cluster/coder-chart`.
- Add tests for `scripts/backup.sh`, `scripts/restore.sh`, and `scripts/check/preflight-config.sh` in CI.
- Review remaining shellcheck info-level notes (`SC2029`, `SC2026`) and decide whether to suppress locally or refactor.
- Add Python unit tests for extracted Streamlit logic; consider a production WSGI server for `webhook/` and add a `/healthz` probe to its deployment if it is ever deployed.
- Validate `cluster/postgresql` demo manifests (update old Postgres image, secret workflow) or archive them if unused.
- Update docs/runbooks after live validation: record provider migration, auth gate decisions, backup/restore results, and any new env requirements.

## Suggested execution order

1. Fill/verify env placeholders and approvals; rotate secrets (P0.1).
2. Dev-edge validation and route comparison (P0.2).
3. Backup/restore test and Alertmanager activation (P0.3).
4. Security surface review + image pinning + logging/resources (P1.1–P1.3).
5. Platform/HA/OPNsense cleanup (P1.4).
6. CI/tests/docs follow-ups (P2).

## Verification checklist

```bash
make check
make preflight
python3 scripts/check/validate-traefik-config.py
python3 scripts/check/check-env-contract.py
python3 scripts/check/check-swarm-conventions.py
bash scripts/check/validate-all-stacks.sh
bash scripts/check/check-secrets.sh
pytest -q webhook/tests
git diff --check
```

For host-side changes, additionally validate on the dev edge and compare the Traefik raw route table before/after deployment; never run live deploys or rotations as part of this plan without explicit operator approval.
