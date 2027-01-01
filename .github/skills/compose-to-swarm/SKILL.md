---
name: compose-to-swarm
description: Convert a Docker Compose file into a deployable Docker Swarm stack for this repository (swarm/<stack>.yml), including Traefik routing, host paths, env contract, makefile/sync/check wiring, and validation. Use when asked to convert, port, or prepare a docker-compose.yml for deployment on cloudy.
---

# Compose to Swarm Stack Conversion

Convert a local Docker Compose file into a production Swarm stack that follows this repository's conventions. Use the `cloudy-swarm` skill for deploying, probing, or debugging the stack after conversion.

## Outcome

A completed conversion has:

- A deployable stack at `swarm/<stack>.yml`
- Every new `${VAR}` documented in `swarm/env/common.env.example` (placeholder values only)
- Stack registered in the validation scripts and makefile
- Host directory handling in `scripts/sync-config.sh` when the stack mounts `/mnt/data/<stack>_*`
- `README.md` stack table/status updated
- Local validation passing

Do not deploy or ask for secrets as part of the conversion unless the user also asks to deploy. Leave the deploy command for the operator.

## 1. Read the source Compose file

Identify:

- Services, images, and whether they are web-facing, internal, or one-shot jobs
- Volumes and configuration mounts (relative paths, named volumes, config files)
- Ports and how the app should be reached (Traefik HTTP router, TCP/UDP, or internal only)
- Environment variables and secrets, including upstream defaults such as `trust`
- Healthchecks and startup ordering (`depends_on` conditions)
- Any init/migration job and whether it is idempotent

## 2. Apply the Swarm translation rules

| Compose construct | Swarm conversion in this repo |
| --- | --- |
| Top-level `name:` | Remove; the stack name is passed to `docker stack deploy` and matches the file name |
| `container_name` | Remove (unsupported in Swarm; the convention checker errors) |
| Web `ports:` | Remove host publishing; add container `expose:` and Traefik labels with `loadbalancer.server.port` |
| TCP/UDP `ports:` | Only keep when the protocol needs direct exposure; use `mode: host` when appropriate and document the LXC/ingress constraint |
| `depends_on` | Remove conditions (`service_healthy`, `service_completed_successfully` are ignored by Swarm); make the app retry/wait, and see the migration rule below |
| `./data/...` bind mount | `/mnt/data/<stack>_<purpose>:/container/path` on shared CephFS |
| `./config` bind mount | `/mnt/data/<stack>_config:/container/config/path` |
| Named/UNNAMED volumes | Prefer host bind mounts under `/mnt/data/<stack>_*` for new stacks (the repo migrated existing state off Docker named volumes) |
| Untagged image (`redis`) or floating tag | Explicitly tag it; pin a release tag via an env var when available; allowlist a floating tag only when intentionally tracking upstream |
| Single-label service host (`postgres:5432`) | `tasks.<stack>_<service>:<port>`; both services must share the overlay `net` |
| `environment:` list style | Mapping style preferred in recent stacks; preserve variable names exactly |
| Secret values in the file | Required interpolation `${VAR:?VAR is required}`; never a fallback secret |
| `restart: unless-stopped` | Keep for parity with existing stacks, and always add the `x-swarm-update` anchor |

Add the standard preamble to every active stack:

```yaml
x-swarm-update: &swarm-update
  update_config:
    parallelism: 1
    delay: 10s
    order: stop-first
    failure_action: rollback
    monitor: 30s
    max_failure_ratio: 0
  rollback_config:
    parallelism: 1
    delay: 5s
    order: stop-first

networks:
  net:
    driver: overlay
    attachable: true
  traefik-public:
    external: true
```

Every service needs `deploy: <<: *swarm-update` (the convention checker enforces `deploy.update_config`).

### One-shot and migration jobs

Swarm does not honor `depends_on` ordering, so a separate migration service can race the app server on every deploy.

- If the migration is idempotent and safe on startup, chain it in front of the main process with `exec`:

  ```yaml
    command:
      - sh
      - -c
      - node ./scripts/self-host-predeploy.js && exec node ./dist/main.js
  ```

- This preserves the upstream "migrate before serve" behavior; the service healthcheck `start_period` should cover the migration time.
- If a migration cannot run automatically, add an explicit make target for a one-off job instead of leaving a `service_completed_successfully` service in the stack.
- Remember that a service starting before its database is reachable will exit and be restarted by Swarm; ensure the app or a small wait step recovers cleanly.

### Secrets and the env contract

- Use `${VAR:?VAR is required}` for passwords, tokens, keys, and other secrets.
- Optional non-secret defaults use `${VAR:-default}`.
- Document every variable referenced by the stack in `swarm/env/common.env.example` (or the relevant `dev`/`prod` example). `scripts/check/check-env-contract.py` fails on undocumented required variables.
- Secret-like names (`PASSWORD`, `SECRET`, `TOKEN`, `API_KEY`, `ACCESS_KEY`, `PRIVATE_KEY`, `JWT`, `ADMIN_PASSWORD`) cannot use a real fallback value; allowed placeholders are `replace-me`, `change-me`, `example`, etc.
- If a secret is embedded in a URL (for example `DATABASE_URL`), document generating URL-safe hex with `openssl rand -hex 24` and note that URL-reserved characters must be avoided.
- Never copy real values from the gitignored `swarm/env/*.env` files into tracked files or examples.

### Images

- Pin a release/tag where practical. Prefer an env var such as `AFFINE_VERSION=0.27.5` with `image: "ghcr.io/...:${AFFINE_VERSION:?AFFINE_VERSION is required}"` for upstream-followed apps.
- Verify the tag exists in the upstream registry before pinning it.
- `latest` and untagged images trigger warnings or errors in `scripts/check/check-swarm-conventions.py`; only extend `FLOATING_IMAGE_ALLOWLIST` for services intentionally tracking upstream.

### Traefik routing

For web-facing services, attach the service to `traefik-public` and use this label order:

```yaml
    networks:
      - net
      - traefik-public
    deploy:
      <<: *swarm-update
      labels:
        - traefik.enable=true
        - traefik.swarm.network=traefik-public
        - traefik.constraint-label=traefik-public
        - traefik.http.routers.<stack>-rtr.entrypoints=https
        - traefik.http.routers.<stack>-rtr.rule=Host(`<host>.${DOMAIN}`)
        - traefik.http.routers.<stack>-rtr.tls.certresolver=le
        - traefik.http.routers.<stack>-rtr.service=<stack>-svc
        - traefik.http.services.<stack>-svc.loadbalancer.server.port=<container-port>
```

- Pick an unused hostname: `grep -rn "rule=Host" swarm/*.yml`. Do not reuse names such as `note`, `doc`, `kb`, `search`, `cloud`, etc.
- Do not add Swarm-hosted routes to `swarm/traefik/services.yml`; that file is only for LAN hosts outside Swarm.
- Do not set a container `hostname` to the public FQDN; use a short service hostname so Docker overlay DNS does not hijack the public name for other containers on `traefik-public`.
- Only add middlewares when required (for example `authentik-fwd@file` for admin tools); do not add `xbot` headers blindly if the app may be affected by its `frameDeny`/CSP headers.

### Stateful services and `/mnt/data`

- Any service that mounts `/mnt/data/...` or runs a database/queue should be pinned to the manager with:

  ```yaml
      placement:
        constraints:
          - node.labels.data == true
  ```

- Name directories `<stack>_<purpose>` (for example `affine_postgres`, `affine_redis`, `affine_storage`, `affine_config`).
- Add a `sync_<stack>()` function in `scripts/sync-config.sh` that runs `ensure_dir "/mnt/data/<dir>"` for each directory, and add the stack to the usage string, `case` dispatch, and `all)` branch.
- If the stack has config files under `swarm/<stack>/`, add a `copy_file` step in `sync_<stack>()` and, if needed, a `.gitignore` exception for its `.env.example` (see `swarm/weknora/`).

### Healthchecks

- Use a binary that actually exists in the image: slim Node images have `node` but no `curl`; Alpine images have `wget`/BusyBox tools.
- Escape container-side variables with `$$` so Compose interpolation does not consume them: `redis-cli -a "$$REDIS_PASSWORD" ping`.
- Set `start_period` long enough for migrations/first boot.
- Example for a Node app without `curl`:

  ```yaml
      test: ["CMD", "node", "-e", "fetch('http://127.0.0.1:3010/info').then(r => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"]
  ```

## 3. Wire the stack into the repository

Update all of these for the new stack:

1. `scripts/check/check-swarm-conventions.py` — add `swarm/<stack>.yml` to `ACTIVE_STACK_FILES`.
2. `scripts/check/check-env-contract.py` — add `swarm/<stack>.yml` to `ACTIVE_STACK_FILES`.
3. `scripts/check/validate-all-stacks.sh` — add `<stack>` to `active_stacks` and `'swarm/<stack>.yml'` to the fallback Python `files` list.
4. `scripts/check/preflight-config.sh` — add `'swarm/<stack>.yml'` to the `active` list.
5. `makefile`:
   - Add `<stack>` to `ALL_STACKS` (deploy order must stay after `core`, which creates `traefik-public`).
   - If no host setup is needed, add `<stack>` to `SIMPLE_DEPLOY_STACKS`.
   - If host directories or config files are needed, add explicit targets and list them in `.PHONY` (do not also put the stack in `SIMPLE_DEPLOY_STACKS`):

     ```make
     deploy-<stack>: STACK := <stack>
     deploy-<stack>: setup-<stack> deploy-stack
     setup-<stack>:
     	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh <stack>
     ```

6. `scripts/sync-config.sh` — add `sync_<stack>()`, update usage, case dispatch, and `all` when host preparation is needed.
7. `swarm/env/common.env.example` — add the new variables with placeholder values and generation notes.
8. `README.md` — add the stack row to the active stack table and update status/notes where relevant.
9. Optional: update `.github/skills/cloudy-swarm/SKILL.md` with host paths, non-obvious probes, or runtime caveats if the stack introduces new operational behavior.
10. Optional: update `.gitignore` only if adding a supported `.env.example` under `swarm/<stack>/`.

## 4. Validate the conversion

Run repository checks:

```bash
make check
```

If the system Python lacks PyYAML on this Mac, use the uv fallback for the Python checks:

```bash
uv run --quiet --with pyyaml make validate
```

Focused checks while iterating:

```bash
uv run --quiet --with pyyaml python3 scripts/check/check-swarm-conventions.py swarm/<stack>.yml
uv run --quiet --with pyyaml python3 scripts/check/check-env-contract.py
bash scripts/check/validate-all-stacks.sh
bash scripts/check/preflight-config.sh
bash scripts/check/check-secrets.sh
yamllint swarm/<stack>.yml
shellcheck -S warning -x scripts/sync-config.sh   # if edited
```

Check target and sync plumbing without touching the host:

```bash
./scripts/sync-config.sh --dry-run <stack>
make -n deploy-<stack> ENV=prod SWARM_HOST=root@192.168.50.250
```

On the Mac there is no Docker CLI, so the stack render checks fall back to YAML parsing. On the Swarm host run the real render/validation once env files are synced:

```bash
make sync-env ENV=prod SWARM_HOST=root@192.168.50.250
make validate-stack STACK=<stack> ENV=prod SWARM_HOST=root@192.168.50.250
```

## 5. Deployment handoff

Tell the operator which new variables to add to the gitignored `swarm/env/common.env` / `swarm/env/<env>.env`, then:

```bash
make sync-env ENV=prod SWARM_HOST=root@192.168.50.250
make deploy-<stack> ENV=prod SWARM_HOST=root@192.168.50.250
```

After deployment, switch to the `cloudy-swarm` skill for `docker service ls`, `docker service ps`, logs, and probes. Use `--since 10m` when inspecting logs.

## Worked example

`swarm/affine.yml` is the current reference conversion:

- Upstream Compose had `affine` (port 3010), `affine_migration`, `redis`, and `postgres`.
- Swarm version keeps `postgres`, `redis`, and `affine`; the idempotent predeploy migration is chained before the server start because Swarm ignores `service_completed_successfully`.
- Relative mounts became `/mnt/data/affine_{postgres,redis,storage,config}`.
- Hosts use `tasks.affine_postgres` / `tasks.affine_redis`.
- Traefik routes `https://affine.${DOMAIN}` to port `3010`.
- Env vars `AFFINE_VERSION`, `AFFINE_DB_PASSWORD`, and `AFFINE_REDIS_PASSWORD` are documented in `swarm/env/common.env.example`.
- `makefile`, `scripts/sync-config.sh`, the four check scripts, and `README.md` were updated.

## Common pitfalls

- Swarm ignores `depends_on` entirely; do not rely on it for ordering.
- Single-label names or VIPs fail in unprivileged Proxmox LXCs; use `tasks.<stack>_<service>`.
- Do not put `container_name` in Swarm services.
- Do not publish web ports; route through Traefik labels on `traefik-public`.
- Use `$$` escaping for container env vars in Compose healthchecks/commands.
- Keep YAML two-space indented, no trailing spaces, and a trailing newline (`yamllint` enforces this).
- Keep stack files free of real secrets and committed example files free of real values.
- Preserve existing environment variable names and service names when converting an existing deployed stack unless the task explicitly asks to change them.
