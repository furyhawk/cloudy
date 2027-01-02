[![CI](https://img.shields.io/github/actions/workflow/status/furyhawk/cloudy/ci.yml?branch=main&style=flat-square&label=CI)](https://github.com/furyhawk/cloudy/actions/workflows/ci.yml)
[![Pages](https://img.shields.io/github/actions/workflow/status/furyhawk/cloudy/pages/pages-build-deployment?style=flat-square&label=Pages)](https://github.com/furyhawk/cloudy/actions/workflows/pages/pages-build-deployment)
[![Docs](https://img.shields.io/badge/docs-GitHub%20Pages-4f46e5?style=flat-square&logo=githubpages&logoColor=white)](https://furyhawk.github.io/cloudy/)
[![Last commit](https://img.shields.io/github/last-commit/furyhawk/cloudy?style=flat-square)](https://github.com/furyhawk/cloudy/commits/main)
[![Commit activity](https://img.shields.io/github/commit-activity/m/furyhawk/cloudy?style=flat-square&label=commit%20activity)](https://github.com/furyhawk/cloudy/graphs/commit-activity)

# cloudy — home server infrastructure

[![Cloudy self-hosted architecture overview](docs/assets/architecture-hero.png)](https://furyhawk.github.io/cloudy/architecture.html)

Personal home-server and lab infrastructure: Docker Swarm stacks for production on Proxmox LXCs, Ansible provisioning, and historical Kubernetes/Helm and local-Compose material archived for reference. [Traefik](https://traefik.io/) fronts the Swarm stacks with Let's Encrypt certificates, CrowdSec protection, and split-horizon DNS via Pi-hole. See the [hosted architecture docs](https://furyhawk.github.io/cloudy/) for a presentation-ready overview with an interactive service map, or [docs/architecture.md](docs/architecture.md) for the Mermaid source.

- [AI](https://bot.furyhawk.lol/): Openwebui.
- [Stock Analysis Assistant](https://fin.furyhawk.lol/): AI assistant using GROQ and llama3.
- [Blog](https://info.furyhawk.lol/)
- [Beyond All Information](https://bai.furyhawk.lol/): analyse your [Beyond All Reason](https://www.beyondallreason.info/) games.
- [CheatSheets](https://cheat.furyhawk.lol/): Collection of cheatsheets.
- [Note](https://note.furyhawk.lol/): Notepad Online.
- [pastebin](https://bin.furyhawk.lol/): Pastebin.
- [Home server](https://github.com/furyhawk/cloudy): Build for ARM64/x86 platform

## Architecture

[![Architecture at a glance](docs/assets/architecture-overview.png)](https://furyhawk.github.io/cloudy/architecture.html)

The [hosted architecture docs](https://furyhawk.github.io/cloudy/) cover the layered blueprint, request path, interactive production service map, stack catalogue, infrastructure layout, design rules, and operations commands. The Mermaid source lives in [`docs/architecture.md`](docs/architecture.md).

## Requirements
- Docker Engine with Swarm mode (`docker stack`) on the deployment hosts
- `make`, `git`, `tar`, `scp`, and SSH access for remote Swarm deploys (`SWARM_HOST=root@<manager>`)
- Python 3 with PyYAML for local validation (`make check`)
- Optional: Docker Compose plugin (for rendering stack config), Ansible, and Helm for the Proxmox/Kubernetes paths
- ARM64/x86_64 compatible images

## Configuration

### Swarm environment
Swarm deployments use a shared file plus one file per environment:

- [`swarm/env/common.env.example`](swarm/env/common.env.example) — shared defaults and documented application variables (placeholders for secrets)
- [`swarm/env/dev.env.example`](swarm/env/dev.env.example) — dev domain, DNS-01 credentials, database hosts, trusted proxies
- [`swarm/env/prod.env.example`](swarm/env/prod.env.example) — production equivalents

Create the gitignored env files (keep them `0600`) and pass `ENV` to make targets:

```bash
cp swarm/env/common.env.example swarm/env/common.env
cp swarm/env/dev.env.example swarm/env/dev.env
chmod 600 swarm/env/common.env swarm/env/dev.env
make deploy-stack ENV=dev STACK=apps SWARM_HOST=root@192.168.50.241
```

Replace every `replace-me`/`change-me` placeholder with a real value. Generate secrets with `openssl rand -base64 32` or `htpasswd -nbB user password` (for `HASHED_PASSWORD`). Never commit real `.env` files, certificates, `acme.json` or key material.

Use `tasks.<service>` names for container-to-container connections: Swarm VIP/IPVS is not available in unprivileged Proxmox LXCs. Legacy `swarm/.env` remains a fallback when the env file is missing; prefer the per-environment files.

### Traefik routing boundary
- `swarm/traefik/services.yml` is the file-provider config for **LAN hosts outside the Swarm** (Proxmox, Pi-hole, Home Assistant, Xiaozhi, RAG hosts). It enforces TLS 1.2+ by default and has an opt-in TLS 1.3 option.
- Swarm-hosted applications must use `traefik.*` labels in their stack file; do not add them to `services.yml`.
- `swarm/traefik/dev_services.yml` is intentionally empty so the dev edge does not request prod certificates and hit Namecheap rate limits.

### Local validation
No Docker CLI or SSH is required for the repository checks:

```bash
make check      # yaml/ruff/shellcheck + Traefik/env/stack/secret checks
make preflight  # advisory audit for legacy IPs, env permissions and stale hosts
```

The same checks run in `.github/workflows/ci.yml`, together with Helm and Ansible syntax checks and the Python tests.

### Backup and restore
- `scripts/backup.sh [--dry-run] [--output DIR] [--path PATH]...` archives the managed config paths (`/mnt/data/config`, `/mnt/data/grafana`, `/mnt/data/prometheus`, `/mnt/data/traefik/acme.json`, Swarm env) plus any extra paths, with a sha256 checksum. Set `SWARM_HOST` to run over SSH.
- `scripts/restore.sh <archive> [--verify|--restore]` verifies into a temporary directory by default; `--restore` is explicit.
- `/mnt/data` is CephFS-backed; use CephFS snapshots or explicit `--path` arguments for large application trees, and take logical database dumps as described in [`plan/production-migration-after-action-report.md`](plan/production-migration-after-action-report.md).
- Keep `/mnt/data/traefik/acme.json` and Swarm env files at mode `0600`; they are secrets.

### Security / rotation notes
The refactor removed historical credentials from tracked files (for example the old PostgreSQL demo Secret, a tracked Nextcloud db env file and default Grafana/application passwords) and added secret scanning. Treat any value that was previously committed as exposed: rotate it and update the gitignored `swarm/env/<env>.env` files. Never put credentials in stack/Ansible/manifest files or committed examples; examples must contain placeholders only.

## Docker Swarm Deployment
The `core` stack creates the `traefik-public` overlay network; prepare the Swarm env files first (see [Swarm environment](#swarm-environment)), then deploy:
```bash
docker swarm init
make deploy-core ENV=prod SWARM_HOST=root@192.168.50.250
docker service logs core_traefik --details
```

Active production stacks (`make deploy-all ENV=prod SWARM_HOST=root@192.168.50.250` deploys them in order):

| Stack | File | Services / hostnames |
| --- | --- | --- |
| `core` | `swarm/core.yml` | Traefik edge, swarm-cronjob, gantry (`dashboard.<domain>`) |
| `crowdsec` | `swarm/crowdsec.yml` | CrowdSec LAPI, socket-proxy, Traefik bouncer |
| `services` | `swarm/services.yml` | API, Postgres, RustFS/S3 (`s3`, `storage`, `drive`), OSRM, Dozzle (`log`), `whoami` (auth-gated) |
| `authentik` | `swarm/authentik.yml` | SSO server/worker (`authentik.<domain>`) |
| `apps` | `swarm/apps.yml` | Jellyfin (`media`), PrivateBin (`bin`/`paste`), Heynote (`note`/`n`), CheatSheets (`cheat`), Meshtastic (`mesh`), Streamlit (`fin`/`bai`), stockbot (`stock`), Adminer (`dbadmin`), site (`blog`/`resume`/apex) |
| `nextcloud` | `swarm/nextcloud.yml` | Nextcloud + Postgres/Redis (`cloud.<domain>`) |
| `docmost` | `swarm/docmost.yml` | Docmost wiki + Redis (`doc.<domain>`) |
| `emqx` | `swarm/emqx.yml` | MQTT broker + MQTTX (`mqtt`, `broker`, `mqttx.<domain>`) |
| `forgejo` | `swarm/forgejo.yml` | Forgejo git forge (`forge.<domain>`) |
| `homeassistant` | `swarm/homeassistant.yml` | Home Assistant (`ha.<domain>`) |
| `monitoring` | `swarm/prometheus-grafana.yml` | Prometheus, Grafana, Blackbox exporter, Node exporter (2 nodes), socket-proxy (`prometheus`, `grafana.<domain>`) |
| `nodepad` | `swarm/nodepad.yml` | Locally built Next.js notepad (`pad.<domain>`) |
| `openwebui` | `swarm/openwebui.yml` | Open WebUI + Ollama + ChromaDB (`bot.<domain>`) |
| `portainer` | `swarm/portainer.yml` | Portainer CE + agents (`portainer`, `port.<domain>`) |
| `searxng` | `swarm/searxng.yml` | SearXNG + Valkey (`search.<domain>`) |
| `secondary` | `swarm/secondary.yml` | Glance (`home`), CyberChef (`cook`), LibreSpeed (`speed`), Linx (`linx`), Wetty (`terminal`), Whisper (`whisper`) |
| `wekan` | `swarm/wekan.yml` | WeKan + FerretDB (`board.<domain>`) |
| `cinder` | `swarm/cinder.yml` | Cinder app (`cinder.<domain>`) |
| `weknora` | `swarm/weknora.yml` | WeKnora knowledge base + Docreader + Postgres/ParadeDB + Redis (`kb.<domain>`) |
| `affine` | `swarm/affine.yml` | AFFiNE workspace + pgvector/Postgres + Redis (`affine.<domain>`) |
| `any` | `swarm/any.yml` | Self-hosted any-sync network for Anytype: 3 sync nodes, coordinator, filenode, consensusnode, netcheck, MongoDB, Redis, Garage, Anytype web client (`any.<domain>`, Authentik-gated), Anytype CLI API (`any-api.<domain>`). Run `make init-any` once before the first deploy ([swarm/any/README.md](swarm/any/README.md)) |

Additional optional stack files live in `swarm/` (for example `adguardhome`, `esphome`, `ghost`, `gitea`, `librechat`, `mailserver`, `outline`, `seafile`, `semaphore`, `thelounge`). Deploy any of them with `make deploy-<stack> ENV=<env> SWARM_HOST=root@<manager>` or `make deploy-stack STACK=<stack>`. To convert a new Docker Compose file into a deployable Swarm stack, follow [`.github/skills/compose-to-swarm/SKILL.md`](.github/skills/compose-to-swarm/SKILL.md). Retired stacks (standalone `grafana`/`prometheus`, `swarmpit`, `swarmprom`, `registry`), the old local-Compose path and migration artifacts are indexed in [`archive/README.md`](archive/README.md).

Stack lifecycle and maintenance targets (set `SWARM_HOST=root@<manager>` to run over SSH, or leave unset to use the local Docker CLI / `DOCKER_CONTEXT`):
```bash
make deploy-stack STACK=apps ENV=prod SWARM_HOST=root@192.168.50.250
make init-any ENV=prod SWARM_HOST=root@192.168.50.250   # one-off any-sync key/config bootstrap
make build-anytype-web SWARM_HOST=root@192.168.50.250    # locally built Anytype web client image
make update-stack STACK=apps ENV=prod SWARM_HOST=root@192.168.50.250
make deploy-all ENV=prod SWARM_HOST=root@192.168.50.250
make validate-stack STACK=apps ENV=prod SWARM_HOST=root@192.168.50.250
make status SWARM_HOST=root@192.168.50.250
make logs STACK=core SERVICE=traefik SINCE=10m SWARM_HOST=root@192.168.50.250
make update-service STACK=core SERVICE=traefik SWARM_HOST=root@192.168.50.250
make rollback-service STACK=core SERVICE=traefik SWARM_HOST=root@192.168.50.250
make scale-service STACK=apps SERVICE=whoami REPLICAS=0 SWARM_HOST=root@192.168.50.250
make remove-stack STACK=<stack> SWARM_HOST=root@192.168.50.250
make prune-images SWARM_HOST=root@192.168.50.250
make backup-volume VOLUME=<volume> SWARM_HOST=root@192.168.50.250
make backup-path BACKUP_PATH=/mnt/data/<dir> SWARM_HOST=root@192.168.50.250
make repair-swarm-dns SWARM_HOST=root@192.168.50.250
```
Deploy targets deploy the current working tree and validate `docker stack config` first; set `PULL=1` to run `git pull` before deploying and `PRUNE=1` to pass `--prune`. Remote deploys copy the stack file to `REMOTE_DIR` (`/root/cloudy` by default) and expect the stack env there (`make sync-env ENV=prod SWARM_HOST=root@192.168.50.250` copies it with `0600`).

## Proxmox LXC Deployment
Full design: [plan/plan-proxmox-lxc.prompt.md](plan/plan-proxmox-lxc.prompt.md).

1. Provision the secondary Pi-hole and dev Swarm LXCs on the Proxmox host `dc10` (the primary resolver stays the existing Pi-hole at `192.168.50.155`):
   ```bash
   PVE_HOST=root@dc10.lan SSH_KEY=~/.ssh/id_ed25519.pub MEMORY_MB=1024 DISK_SIZE=8 ./scripts/create-lxc-proxmox.sh --pihole
   PVE_HOST=root@dc10.lan SSH_KEY=~/.ssh/id_ed25519.pub ./scripts/create-lxc-proxmox.sh --dev
   ```
   This creates `pihole` (LXC 240, `192.168.50.240`) and `cloudy-dev-01` (LXC 241, `192.168.50.241`). Install Pi-hole in the new `pihole` LXC with the official installer before step 2. New containers use the `debian-13-standard` template. Existing Debian 12 (`bookworm`) LXCs can be upgraded in place with `./scripts/create-lxc-proxmox.sh --upgrade --<profile>`; the script rewrites apt sources (including the Docker repo) from `bookworm` to `trixie`, runs `apt update`, `apt upgrade --without-new-pkgs`, `apt full-upgrade`, `apt autoremove --purge -y`, and `apt modernize-sources --yes`, then verifies Debian 13. Restart services or reboot the CT after the upgrade.
   LXCs default to a Ceph RBD rootfs (`DISK_STORAGE=ceph_pool`) and a CephFS `/mnt/data` mount (`DATA_PATH=/mnt/pve/cephfs/cloudy-<env>`). On cluster `norfolk`, `ceph_pool` and the `cephfs` storage are registered and active (`cephfs` mounts at `/mnt/pve/cephfs`), and `/mnt/pve/cephfs/cloudy-dev` is chowned `100000:100000` for the unprivileged container idmap. On another cluster register CephFS first (`pvesm add cephfs cephfs --content backup,snippets,vztmpl,iso --fs-name cephfs`) or override `DISK_STORAGE`/`DATA_PATH`.
2. Configure the Pi-hole wildcard (`*.dev.furyhawk.lol -> 192.168.50.241`) and upstreams on both resolvers (`pihole` = `.155`, `pihole2` = `.240`) using `ansible/inventory/dev.yml`:
   ```bash
   make pihole ENV=dev
   ```
   The playbook enables `misc.etc_dnsmasq_d` (`pihole-FTL --config misc.etc_dnsmasq_d true`), sets `dns.upstreams` (`8.8.8.8`, `8.8.4.4`), writes `/etc/dnsmasq.d/99-cloudy.conf` and restarts `pihole-FTL`; Pi-hole v6 ignores `/etc/dnsmasq.d` until `etc_dnsmasq_d` is true. It is idempotent on both hosts.
   Then update OPNsense DHCP (`Services > DHCPv4 > LAN > DNS servers`) from `192.168.50.155, 1.1.1.1` to `192.168.50.155, 192.168.50.240` so failover also resolves the dev wildcard, and renew client leases.
3. Create the per-environment files from the examples and fill in secrets (they are gitignored):
   ```bash
   cp swarm/env/common.env.example swarm/env/common.env
   cp swarm/env/dev.env.example swarm/env/dev.env
   ```
   DNS-01 uses Namecheap: set `NAMECHEAP_API_USER` / `NAMECHEAP_API_KEY`, enable API access in Namecheap, whitelist the host's egress IPv4, and keep the domain on Namecheap BasicDNS. Namecheap rewrites the full host list per challenge, so serialize cert issuance or prefer a wildcard certificate; if Namecheap API access is a blocker for dev, use the local step-ca option in the plan.
4. Bootstrap Docker, Swarm, node labels, `/mnt/data`, and the Traefik dynamic config on the LXC:
   ```bash
   make bootstrap ENV=dev
   ```
   The playbook disables the Debian template's Postfix (it binds port 25 and blocks Traefik's host-mode port 25). `traefik-public` is created by the `core` stack, not by bootstrap. The dev edge gets `swarm/traefik/dev_services.yml` (empty) via `traefik_dynamic_config_file` rather than `services.yml`: prod routers in `services.yml` each trigger a Namecheap DNS-01 challenge at Traefik startup and flood the API (`Too many requests` / `setHosts` 405 races).
5. Deploy `core` from a workstation. Over SSH directly (works from this Mac, which has no Docker CLI) or through a Docker context:
   ```bash
   make sync-env ENV=dev SWARM_HOST=root@192.168.50.241
   make deploy-core ENV=dev SWARM_HOST=root@192.168.50.241
   make deploy-stack ENV=dev STACK=services SWARM_HOST=root@192.168.50.241
   ```
   Or with a Docker context:
   ```bash
   docker context create cloudy-dev --docker "host=ssh://root@192.168.50.241"
   make deploy-core ENV=dev DOCKER_CONTEXT=cloudy-dev EDGE_HOST=root@192.168.50.241
   make deploy-stack ENV=dev STACK=services DOCKER_CONTEXT=cloudy-dev
   ```
   Setting `SWARM_HOST`, `EDGE_HOST`, or `DOCKER_CONTEXT` skips the local `setup-traefik` copy; Ansible already placed `/mnt/data/config/traefik/services.yml` and `/mnt/data/traefik/acme.json`. Without any of them, the targets work locally and fall back to `swarm/.env` when no env file exists. Add any remaining stack-specific variables from `swarm/.env` to the new env file as you migrate each stack.
6. Validate:
   ```bash
   dig +short app.dev.furyhawk.lol @192.168.50.155
   curl -I https://dashboard.dev.furyhawk.lol   # 401 basic auth, valid Let's Encrypt cert
   curl -I http://dashboard.dev.furyhawk.lol    # 301 -> https
   ssh root@192.168.50.241 docker service ls
   ```
7. Production uses the same commands with the prod profile/inventory/env (the prod LXCs live on `dc00`, `192.168.50.210`):
   ```bash
   PVE_HOST=root@192.168.50.210 ./scripts/create-lxc-proxmox.sh --prod-manager
   PVE_HOST=root@192.168.50.210 ./scripts/create-lxc-proxmox.sh --prod-worker
   cp swarm/env/prod.env.example swarm/env/prod.env
   make bootstrap ENV=prod
   make sync-env ENV=prod SWARM_HOST=root@192.168.50.250
   make deploy-core ENV=prod SWARM_HOST=root@192.168.50.250
   ```

### Production Swarm status

- Production Swarm now runs on `cloudy-prod-01` (LXC 250, `192.168.50.250`, manager/data) and `cloudy-prod-02` (LXC 251, `192.168.50.251`, worker) on `dc00`, with `/mnt/data` on CephFS (`/mnt/pve/cephfs/cloudy-prod`) and `/var/media` from the shared CIFS media mount.
- The old host `cloudy.local` (LXC 906, `dc10`) is stopped with `onboot=0` and kept for rollback. `192.168.50.220` was added as `net1`/`eth1` on CT 250 so the existing OPNsense DNAT rules continue to reach the new edge without any router changes; public DNS still points at the same WAN IP.
- All 18 existing production stacks are deployed; `weknora` and `affine` are prepared for deployment. `monitoring` is deployed from `swarm/prometheus-grafana.yml`; `nodepad:latest` is loaded from the locally built image. `any` (any-sync) also needs the one-off `make init-any` host bootstrap before its first `make deploy-any`, and its locally built `anytype-web:local` image (see [swarm/any/README.md](swarm/any/README.md)).
- **Swarm VIP/IPVS is not available inside unprivileged Proxmox LXCs** (`operation not permitted` when Docker creates IPVS services). Use `tasks.<service>` DNS names for container-to-container connections instead of single-label service names (for example `DATABASE__HOSTNAME=tasks.postgres_db` in `swarm/env/prod.env`, `tasks.nextcloud_db`/`tasks.nextcloud_redis`, `tasks.docmost_redis`, `tasks.openwebui_chromadb`/`tasks.openwebui_ollama`). The services must share an overlay network for `tasks.*` DNS to resolve.
- Remove search domains from the LXCs (`pct set <vmid> --delete searchdomain`): combined with public `*.furyhawk.lol` wildcard DNS, a search domain hijacks single-label lookups to the public IP.
- LAN DNS is split-horizon: both Pi-holes resolve `dev.furyhawk.lol` → `192.168.50.241` and production `furyhawk.lol` (apex + subdomains) → `192.168.50.250`, while public DNS still resolves to the WAN IP.
- Swarm hardening: all active stacks define update/rollback policy (`x-swarm-update`), `api_server` waits for Postgres and has a healthcheck, and monitoring includes blackbox HTTPS/TCP probes plus node-exporter on both Swarm nodes (20 Prometheus targets, 30s scrapes). Blackbox probes resolve through the split-horizon LAN Pi-holes, hit `https://` targets directly without following redirects, and use 10s/15s timeouts to avoid false downs from WAN NAT hairpin latency. The **Server Health & Issue Detection** Grafana dashboard covers node CPU/memory/disk/network, probe failures, TLS expiry, Traefik 5xx and CrowdSec activity.
- Cutover record/rollback details and prod runbooks are in [.github/skills/cloudy-swarm/SKILL.md](.github/skills/cloudy-swarm/SKILL.md).
- See [plan/production-migration-after-action-report.md](plan/production-migration-after-action-report.md) for the after-action report and maintenance guide.

All `make deploy-<stack>` and `deploy-stack` targets now share the same env/context/SSH flow; use `ENV` plus `SWARM_HOST` (or `DOCKER_CONTEXT`) for the new LXC hosts. `make deploy-all ENV=prod SWARM_HOST=root@192.168.50.250` deploys the active production stacks in order.

## CrowdSec Runbook (Swarm + Traefik)

All `make` targets below honor `ENV` and `SWARM_HOST` (for example `ENV=prod SWARM_HOST=root@192.168.50.250`).

### 1) Set keys in swarm env
In `swarm/env/$(ENV).env` (or the legacy fallback `swarm/.env`), set:

```env
CROWDSEC_LAPI_KEY=<openssl rand -base64 32>
CROWDSEC_BOUNCER_KEY=<openssl rand -base64 32>
```

### 2) Deploy CrowdSec stack
```bash
make deploy-crowdsec
```

### 3) Register the Traefik bouncer
```bash
make register-crowdsec-bouncer
```

### 4) (Re)deploy Traefik core
This ensures the global HTTPS forwardAuth middleware is active.

```bash
make deploy-core
```

### 5) Verify health and wiring
```bash
docker service ls | grep crowdsec
docker service logs --since 10m crowdsec_traefik-bouncer
docker service logs --since 10m core_traefik
docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec
```

CrowdSec runs in Swarm detection mode on a manager node and enumerates services, so
`socket-proxy` must allow the `SERVICES` section (enabled in `swarm/crowdsec.yml`);
without it the agent exits with `service list err: ... 403 Forbidden`. Logs are read
from services that opt in via `deploy.labels`
(`crowdsec.enable=true` + `crowdsec.labels.type=traefik`, see `swarm/core.yml`), not
from container labels.

### 6) Verify decisions and blocking
```bash
# Show parser/scenario metrics
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli metrics

# Add a temporary test decision for your client IP and verify HTTPS returns 403
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli decisions add --ip <YOUR_TEST_IP>
```

Cleanup test decision when done:

```bash
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli decisions delete --ip <YOUR_TEST_IP>
```

### 7) Optional: enable CrowdSec Console (web UI)
1. Open https://app.crowdsec.net and create/get an enrollment key for this instance.
2. In `swarm/env/$(ENV).env` (or the legacy fallback `swarm/.env`), set:

```env
CROWDSEC_ENROLL_KEY=<paste_enroll_key_from_console>
CROWDSEC_ENROLL_INSTANCE_NAME=swarm-edge-01
CROWDSEC_ENROLL_TAGS=swarm,traefik,production
```

3. Enroll the running instance:

```bash
make enroll-crowdsec
```

Enrollment is deliberately not part of the service definition: the image entrypoint
runs `cscli console enroll` under `set -e`, so a rejected key (expired, revoked,
already used) kills the container and the service crash-loops. `make enroll-crowdsec`
runs the same command against the live container, where a failure is reported without
taking the agent down.

4. Confirm enrollment:

```bash
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli console status
```

5. Access the web UI at https://app.crowdsec.net (your instance should appear under your organization).

If an older deployment is crash-looping with
`cscli console enroll: ... API error: Forbidden`, remove `CROWDSEC_ENROLL_KEY` from
the active env file (`swarm/env/$(ENV).env` or `swarm/.env`) and from the shell running `make`, then run `make deploy-crowdsec`.

### Tuning: trusted IPs and ban length
`make setup-crowdsec` syncs two extra files to the host and `swarm/crowdsec.yml`
bind-mounts them into the `crowdsec` service:

| Repo file | Host path | Container path |
| --- | --- | --- |
| `swarm/crowdsec/whitelists.yaml` | `/mnt/data/crowdsec/whitelists.yaml` | `/etc/crowdsec/parsers/s02-enrich/local-whitelists.yaml` |
| `swarm/crowdsec/profiles.yaml` | `/mnt/data/crowdsec/profiles.yaml` | `/etc/crowdsec/profiles.yaml` |

- Whitelist entries under `ip:` / `cidr:` never produce alerts, so they can never be
  banned. Defaults are loopback plus RFC1918/ULA ranges. Only list ranges that reach
  Traefik with their own source IP — if an upstream firewall SNATs internet traffic
  into one of them, every client is effectively whitelisted.
- The local profile bans for `1h` instead of the stock 4h, which limits the cost of a
  false positive (aggressive crawl, auth retry loop, SPA 404s).

Apply changes with:

```bash
make deploy-crowdsec
docker service logs --since 5m crowdsec_crowdsec
```

Decisions created before the change keep their old duration; clear them so the shorter
ban applies immediately:

```bash
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli decisions delete --all
```

Confirm the whitelist loaded:

```bash
docker exec -it $(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) cscli parsers list | grep local-whitelist
```

### Running without CrowdSec
`core_traefik` applies `crowdsec-bouncer@swarm` to the `https` entrypoint. If the
bouncer is gone, every HTTPS router fails with
`dial tcp: lookup tasks.crowdsec_traefik-bouncer ... no such host`.

Remove the stack and disable the middleware together:

```bash
make remove-crowdsec
# in the active env file (swarm/env/$(ENV).env or swarm/.env)
TRAEFIK_HTTPS_MIDDLEWARES=
make deploy-core
```

Re-enable by setting `TRAEFIK_HTTPS_MIDDLEWARES=crowdsec-bouncer@swarm` in the
active env file and redeploying core after the bouncer is registered.

## Traefik Notes

### Basic-auth hashes
When referencing basic-auth password hashes in Swarm stack labels, double every `$` so Compose interpolation used by `docker stack` does not consume the hash. Do not double them when they are not evaluated, such as in Ansible's `docker_container` module.

```bash
echo $(htpasswd -nB user) | sed -e s/\\$/\\$\\$/g
```

```yaml
labels:
  - "traefik.http.middlewares.test-auth.basicauth.users=test:$$apr1$$H6uskkkW$$IgXLP6ewTrSuBkTrqE8wj/,test2:$$apr1$$d9hr9HBB$$4HxwgUir3HP4EsggP/QNo0"
```

### Security headers
Reference values for a Traefik headers middleware:
```
# Enable HTTP Strict Transport Security (HSTS) to force clients to always connect via HTTPS
Strict-Transport-Security "max-age=31536000; includeSubDomains; preload"

# Enable cross-site filter (XSS) and tell browser to block detected attacks
X-XSS-Protection "1; mode=block"

# Prevent some browsers from MIME-sniffing a response away from the declared Content-Type
X-Content-Type-Options "nosniff"

# Disable some features
Permissions-Policy "accelerometer=(),ambient-light-sensor=(),autoplay=(),camera=(),encrypted-media=(),focus-without-user-activation=(),geolocation=(),gyroscope=(),magnetometer=(),microphone=(),midi=(),payment=(),picture-in-picture=(),speaker=(),sync-xhr=(),usb=(),vr=()"

# Disable some features (legacy)
Feature-Policy "accelerometer 'none';ambient-light-sensor 'none'; autoplay 'none';camera 'none';encrypted-media 'none';focus-without-user-activation 'none'; geolocation 'none';gyroscope 'none';magnetometer 'none';microphone 'none';midi 'none';payment 'none';picture-in-picture 'none'; speaker 'none';sync-xhr 'none';usb 'none';vr 'none'"

# Referer
Referrer-Policy "no-referrer"

# X-Robots-Tag
X-Robots-Tag "noindex, noarchive, nofollow"
```
