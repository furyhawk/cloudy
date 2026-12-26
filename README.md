![GitHub commit activity](https://img.shields.io/github/commit-activity/m/furyhawk/cloudy)

# Webapp + Streamlit + Traefik + Docker
This simple project uses Traefik as a reverse proxy to a Streamlit application and handles SSL certs with Lets Encrypt.

- [AI](https://bot.furyhawk.lol/): OpenwebUI.
- ~~[Chat](https://chat.furyhawk.lol/): Chat with AI.~~
- [Stock Analysis Assistant](https://fin.furyhawk.lol/): AI assistant using GROQ and llama3.
- ~~[Redlib](https://redlib.furyhawk.lol/): Reddit libre.~~
- [Blog](https://info.furyhawk.lol/)
- [Beyond All Information](https://bai.furyhawk.lol/): analyse your [Beyond All Reason](https://www.beyondallreason.info/) games.
- [CheatSheets](https://cheat.furyhawk.lol/): Collection of cheatsheets.
- [Forum](https://forum.furyhawk.lol/): Host your own forum.
- [Neural Network Playground](https://furyhawk.github.io/playground): Understand neural network visually.
- [Note](https://note.furyhawk.lol/): Notepad Online.
- [pastebin](https://bin.furyhawk.lol/): Pastebin.
- [Home server](https://github.com/furyhawk/cloudy): Build for ARM64 platform

## Requirements
- Docker Compose
- Build for ARM64/x86 platform

## Production Deployment
1. `git clone https://github.com/furyhawk/cloudy.git`
2. `cd cloudy`
3. `git submodule update --init --recursive`
4. In `compose/traefik/traefik.yml`, change `example@test.com` to your email.
5. In `compose/traefik/traefik.yml`, change `example.com` to your domain.
6. `sudo apt-get install build-essential` (if not already installed) to use makefile.
7. `mkdir ~/st-sync` syncthing folder.
8. `mkdir ~/site` public site folder.
9. `mkdir ./compose/config` to store config.
10. `cp .env.example ./compose/.env && cp .env ~/config/.env`
11. `cp ./compose/config/conf.php ~/config/conf.php`
12. `cp usersfile.example ./compose/usersfile`
13. `make serve`

## Docker Swarm Deployment
```
docker swarm init
docker network create -d overlay --attachable traefik-public
make deploy-core

docker service logs core_traefik --details
```

Stack lifecycle and maintenance targets (set `SWARM_HOST=root@<manager>` to run over SSH, or leave unset to use the local Docker CLI / `DOCKER_CONTEXT`):
```bash
make deploy-stack STACK=apps ENV=prod SWARM_HOST=root@192.168.50.250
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
```
Deploy targets deploy the current working tree and validate `docker stack config` first; set `PULL=1` to run `git pull` before deploying and `PRUNE=1` to pass `--prune`. Remote deploys copy the stack file to `REMOTE_DIR` (`/root/cloudy` by default) and expect the stack env there (`make sync-env ENV=prod SWARM_HOST=root@192.168.50.250` copies it with `0600`).

## Proxmox LXC Deployment (Migration Path)
Full design: [plan/plan-proxmox-lxc.prompt.md](plan/plan-proxmox-lxc.prompt.md).

1. Provision the secondary Pi-hole and dev Swarm LXCs on the Proxmox host `dc10` (the primary resolver stays the existing Pi-hole at `192.168.50.155`):
   ```bash
   PVE_HOST=root@dc10.lan SSH_KEY=~/.ssh/id_ed25519.pub MEMORY_MB=1024 DISK_SIZE=8 ./scripts/create-lxc-proxmox.sh --pihole
   PVE_HOST=root@dc10.lan SSH_KEY=~/.ssh/id_ed25519.pub ./scripts/create-lxc-proxmox.sh --dev
   ```
   This creates `pihole` (LXC 240, `192.168.50.240`) and `cloudy-dev-01` (LXC 241, `192.168.50.241`). Install Pi-hole in the new `pihole` LXC with the official installer before step 2.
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
   make deploy-core ENV=prod DOCKER_CONTEXT=cloudy-prod EDGE_HOST=root@192.168.50.250
   ```

### Production migration status (completed)

- Production Swarm now runs on `cloudy-prod-01` (LXC 250, `192.168.50.250`, manager/data) and `cloudy-prod-02` (LXC 251, `192.168.50.251`, worker) on `dc00`, with `/mnt/data` on CephFS (`/mnt/pve/cephfs/cloudy-prod`) and `/var/media` from the shared CIFS media mount.
- The old host `cloudy.local` (LXC 906, `dc10`) is stopped with `onboot=0` and kept for rollback. `192.168.50.220` was added as `net1`/`eth1` on CT 250 so the existing OPNsense DNAT rules continue to reach the new edge without any router changes; public DNS still points at the same WAN IP.
- All 18 production stacks are deployed. `monitoring` is deployed from `swarm/prometheus-grafana.yml`; `nodepad:latest` is loaded from the locally built image.
- **Swarm VIP/IPVS is not available inside unprivileged Proxmox LXCs** (`operation not permitted` when Docker creates IPVS services). Use `tasks.<service>` DNS names for container-to-container connections instead of single-label service names (for example `DATABASE__HOSTNAME=tasks.postgres_db` in `swarm/env/prod.env`, `tasks.nextcloud_db`/`tasks.nextcloud_redis`, `tasks.docmost_redis`, `tasks.openwebui_chromadb`/`tasks.openwebui_ollama`). The services must share an overlay network for `tasks.*` DNS to resolve.
- Remove search domains from the LXCs (`pct set <vmid> --delete searchdomain`): combined with public `*.furyhawk.lol` wildcard DNS, a search domain hijacks single-label lookups to the public IP.
- LAN DNS is split-horizon: both Pi-holes resolve `dev.furyhawk.lol` → `192.168.50.241` and production `furyhawk.lol` (apex + subdomains) → `192.168.50.250`, while public DNS still resolves to the WAN IP.
- Swarm hardening: all stacks define update/rollback policy (`x-swarm-update`), `api_server` waits for Postgres and has a healthcheck, and monitoring includes blackbox HTTP/TCP probes (18 Prometheus targets).
- Cutover record/rollback details and prod runbooks are in [.github/skills/cloudy-swarm/SKILL.md](.github/skills/cloudy-swarm/SKILL.md).
- See [plan/production-migration-after-action-report.md](plan/production-migration-after-action-report.md) for the after-action report and maintenance guide.

All `make deploy-<stack>` and `deploy-stack` targets now share the same env/context/SSH flow; use `ENV` plus `SWARM_HOST` (or `DOCKER_CONTEXT`) for the new LXC hosts. `make deploy-all ENV=prod SWARM_HOST=root@192.168.50.250` deploys the active production stacks in order.

## CrowdSec Runbook (Swarm + Traefik)

### 1) Set keys in swarm env
In `swarm/.env`, set:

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
2. In `swarm/.env`, set:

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
`swarm/.env` (and from the shell running `make`) and run `make deploy-crowdsec`.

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
# in swarm/.env
TRAEFIK_HTTPS_MIDDLEWARES=
make deploy-core
```

Re-enable by setting `TRAEFIK_HTTPS_MIDDLEWARES=crowdsec-bouncer@swarm` in `swarm/.env`
and redeploying core after the bouncer is registered.

### Notes:
```yaml
# Declaring the user list
#
# Note: when used in docker-compose.yml all dollar signs in the hash need to be doubled for escaping.
# To create user:password pair, it's possible to use this command:
# echo $(htpasswd -nB user) | sed -e s/\\$/\\$\\$/g
#
# Also note that dollar signs should NOT be doubled when they not evaluated (e.g. Ansible docker_container module).
labels:
  - "traefik.http.middlewares.test-auth.basicauth.users=test:$$apr1$$H6uskkkW$$IgXLP6ewTrSuBkTrqE8wj/,test2:$$apr1$$d9hr9HBB$$4HxwgUir3HP4EsggP/QNo0"
```

### TODO:

middleware:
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
