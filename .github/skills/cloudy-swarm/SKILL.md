---
name: cloudy-swarm
description: Inspect, debug, and deploy this repository's Docker Swarm stacks on the live host over SSH. Use when asked to check services, logs, health, container data, or deploy/update stacks on cloudy.
---

# Cloudy Swarm Host

This Mac has no Docker CLI. The live production Docker Swarm runs on `cloudy-prod-01` (`192.168.50.250`) and worker `cloudy-prod-02` (`192.168.50.251`), both LXCs on Proxmox node `dc00`, managed over SSH as root. `192.168.50.220` is kept as an alias interface (`eth1`) on CT 250 so the existing OPNsense DNAT rules keep working; the legacy CT `906` (`swarm`, `dc10`) is stopped with `onboot=0` for rollback.

## Connection and layout

- SSH into the prod Swarm manager: `ssh root@192.168.50.250`; worker: `ssh root@192.168.50.251`
- SSH into the prod Proxmox host: `ssh root@192.168.50.210` (`dc00`); dev/old hosts: `ssh root@dc10.lan` (`dc10`, `192.168.50.211`)
- SSH into the Pi-hole DNS host: `ssh user@pi.local` (`192.168.50.155`; key auth works, and `user` has passwordless sudo).
- Stack files copied to the prod manager: `/root/cloudy/swarm/`
- Stack interpolation environment on prod: `set -a; . /root/cloudy/swarm/env/common.env; . /root/cloudy/swarm/env/prod.env; set +a` (`swarm/env/prod.env` is gitignored).
- Host `/var/lib/docker` requires root, so use throwaway containers to read volumes and databases.
- No temporary files or helpers need to stay on the host after debugging.

## Proxmox and Ceph layout

- Proxmox cluster `norfolk` (quorate): `dc00` `192.168.50.210`, `dc09` `192.168.50.209`, `dc10` `192.168.50.211`.
- Storages (`pvesm status`): `ceph_pool` (RBD, content `images,rootdir` — the default rootfs storage), `cephfs` (CephFS, mounted at `/mnt/pve/cephfs`, content `backup,iso,vztmpl,snippets`, `options noatime`), `media` (CIFS `//192.168.50.178/media`, active on all three nodes, mounted at `/mnt/pve/media`, content `images`, `smbversion 3.11`, `options cache=loose,actimeo=60,closetimeo=60,nobrl`), `local` (dir: templates/ISO/backup), `local-lvm` (lvmthin on `dc00` and `dc10` only).
- Ceph: 3 MONs (`dc00`, `dc09`, `dc10`), active MGR and MDS on `dc10`, 5 OSDs (3 on `dc10`, 1 on `dc00`, 1 on `dc09`). `ceph -s` currently reports `HEALTH_WARN` (insecure key types, older daemons). CRUSH rule `replicated_rule` chooses by host; `ceph_pool` is size 2 / min_size 2.
- CephFS storage `cephfs` is registered cluster-wide (`pvesm add cephfs cephfs --content backup,snippets,vztmpl,iso --fs-name cephfs`) and active on `dc10`; `/mnt/pve/cephfs/cloudy-dev` exists, owned `100000:100000` for the unprivileged LXC idmap.
- LXC migration aborts with `cannot migrate local bind mount point 'mp0'` unless shared bind mounts carry `shared=1`: `pct set <vmid> --mp0 /mnt/pve/cephfs/cloudy-prod,mp=/mnt/data,backup=0,shared=1` (CT stopped; the path must be mounted at the same location on the target node, which CephFS is).
- `dc00`/`dc10` boot ordering: `/etc/systemd/system/pve-guests.service.d/wait-mounts.conf` sets `RequiresMountsFor=/etc/pve` and `ExecStartPre=-/usr/sbin/pvesm status`, so PVE activates/mounts its CephFS and CIFS storages (`/mnt/pve/cephfs`, `/mnt/pve/media`) before onboot LXCs 250/251 start — neither path has a persistent systemd mount unit, so `RequiresMountsFor` alone is a no-op at boot. `dc10` keeps the old fstab `/mnt/media` automount only for CT 906 rollback; `dc00`'s is removed. `vmbr3` is `auto` in `/etc/network/interfaces` for VMs 101/302.
- LXC `250` (`cloudy-prod-01`, running on `dc00`, `192.168.50.250` + alias `192.168.50.220` on `net1`/`eth1`): Debian 12, unprivileged, `nesting=1,keyctl=1`, 4 cores / 16 GiB, rootfs `ceph_pool:vm-250-disk-0` (256G), `mp0: /mnt/pve/cephfs/cloudy-prod` → `/mnt/data` (CephFS), `mp1: /mnt/pve/media` → `/var/media` (shared CIFS media), Swarm manager/leader, labels `data=true`, `traefik-public.traefik-public-certificates=true` (worker has no custom labels). All 18 prod stacks are deployed; `weknora` and `affine` are prepared for deployment (monitoring stack file is `swarm/prometheus-grafana.yml`, stack name `monitoring`; `nodepad:latest` is loaded from the local build).
- LXC `251` (`cloudy-prod-02`, running on `dc00`, `192.168.50.251`): Debian 12, unprivileged, `nesting=1,keyctl=1`, 4 cores / 8 GiB, rootfs `ceph_pool:vm-251-disk-0` (80G), same `mp0`/`mp1`, Swarm worker.
- LXC `906` (`swarm`, old prod, `dc10`, `192.168.50.220`): Alpine, unprivileged, 6 cores / 23 GiB RAM, rootfs `ceph_pool:vm-906-disk-0` (258G), `mp1: /mnt/media` (CIFS share at `/var/media`). **Stopped with `onboot=0` after cutover**; keep it untouched for rollback. Never start it while CT 250 owns `192.168.50.220`.
- LXC `241` (`cloudy-dev-01`, running on `dc10`, `192.168.50.241`): Debian 12, unprivileged, `nesting=1,keyctl=1`, 4 cores / 12 GiB, rootfs `ceph_pool:vm-241-disk-0` (64G), `mp0: /mnt/pve/cephfs/cloudy-dev` → `/mnt/data` (CephFS). Bootstrapped: Docker 29.10.2, Swarm leader, label `traefik-public.traefik-public-certificates=true`, `/mnt/data/traefik/acme.json` (0600). Stack `core` is deployed: `core_traefik` 1/1 healthy (traefik:v3.8.3), `core_cronjob` 1/1, `core_gantry` 0/0; the core stack created the `traefik-public` overlay network. Postfix is disabled in the CT (it held port 25 and blocked Traefik's host-mode port 25). The edge dynamic config is `swarm/traefik/dev_services.yml` copied to `/mnt/data/config/traefik/services.yml` — deliberately empty so Traefik does not trigger Namecheap DNS-01 for every prod router. `acme.json` holds a valid Let's Encrypt cert for `dashboard.dev.furyhawk.lol` (issued via Namecheap DNS-01) and nothing else.
- LXC `240` (`pihole`, running on `dc10`, `192.168.50.240`): Debian 12, unprivileged, 1 core / 1 GiB, rootfs `ceph_pool:vm-240-disk-0` (8G); secondary Pi-hole v6 resolver.
- LXC `105` (`nfs`, stopped on `dc10`, `192.168.50.225`): rootfs `ceph_pool:vm-105-disk-0`.

Proxmox probes (read-only):

```bash
ssh root@dc10.lan 'pct list'
ssh root@192.168.50.210 'pct config 250 && pct config 251'
ssh root@192.168.50.250 'docker node ls && docker service ls'
ssh root@192.168.50.250 'docker service logs --since 10m core_traefik'
ssh root@dc10.lan 'pct config 906'   # legacy host, kept stopped for rollback
ssh root@dc10.lan 'pvesm status'
ssh root@dc10.lan 'ceph -s && ceph osd tree'
ssh root@dc10.lan 'pvesh get /cluster/status'
```

Provisioning LXCs for the migration uses the same SSH target:

```bash
PVE_HOST=root@dc10.lan ./scripts/create-lxc-proxmox.sh --dev
```

New LXCs default to the Debian 13 template (`TEMPLATE_SERIES=debian-13-standard`). Existing Debian 12 (`bookworm`) LXCs can be upgraded in place:

```bash
PVE_HOST=root@192.168.50.210 ./scripts/create-lxc-proxmox.sh --upgrade --prod-manager
PVE_HOST=root@192.168.50.210 ./scripts/create-lxc-proxmox.sh --upgrade --prod-worker
```

The upgrade mode rewrites apt sources (including the Docker repository) from `bookworm` to `trixie`, then runs noninteractive `apt update`, `apt -y upgrade --without-new-pkgs`, `apt -y full-upgrade`, `apt -y autoremove --purge`, and `apt modernize-sources --yes`; it preserves existing conffiles and leaves stopped containers stopped again. Restart services or reboot the CT after upgrading; take backups/snapshots first for production nodes.

The script defaults to `DISK_STORAGE=ceph_pool`; `/mnt/data` expects a mounted CephFS under `/mnt/pve/...` (register CephFS as a Proxmox storage first, or override `DATA_PATH`).

## Pi-hole DNS host

- `pi.local` is `192.168.50.155` (hostname `pi`), Debian 13 trixie, Pi-hole v6 (Core v6.7, Web v6.6.2, FTL v6.9.1); standalone, not in Swarm. Its UI is routed at `pihole.furyhawk.lol` via `swarm/traefik/services.yml`.
- Wildcards are configured on both resolvers in `/etc/dnsmasq.d/99-cloudy.conf`: `address=/dev.furyhawk.lol/192.168.50.241` + `local=/dev.furyhawk.lol/`, plus `address=/furyhawk.lol/192.168.50.250` so LAN clients resolve production hostnames directly to the new prod edge instead of hairpinning through the public WAN IP. `/etc/pihole/pihole.toml` has `misc.etc_dnsmasq_d = true` (set via `pihole-FTL --config misc.etc_dnsmasq_d true`). `listeningMode = "LOCAL"`. Dev resolves apex, subdomains, and deep names to `.241`; prod apex and subdomains resolve to `.250`; AAAA is NODATA, other zones forward upstream.
- Pi-hole v6 does **not** read `/etc/pihole/dnsmasq.d`; custom dnsmasq files belong in `/etc/dnsmasq.d` and require `misc.etc_dnsmasq_d = true` (or use `misc.dnsmasq_lines`). Always restart `pihole-FTL` after edits.
- `ansible/Playbooks/pihole.yml` (via `make pihole ENV=dev`) is idempotent: it enables `misc.etc_dnsmasq_d` with `pihole-FTL --config`, sets `dns.upstreams` to `8.8.8.8`, `8.8.4.4`, writes `/etc/dnsmasq.d/99-cloudy.conf`, and restarts `pihole-FTL`. `ansible/inventory/dev.yml` uses `ansible_user: user` for the `pihole` host (`.155`), root for `pihole2` (`.240`), and `pihole_edge_ip: 192.168.50.241`.
- Secondary resolver `pihole2`: `ssh root@192.168.50.240` (LXC 240, Pi-hole v6.7/FTL 6.9.1 installed via the official installer with a pre-seeded `/etc/pihole/pihole.toml` to take the non-interactive update path). Same wildcard and upstreams as `.155`; both `dig` outputs match.
- DHCP: OPNsense (`192.168.50.1`, web UI reachable, no SSH/API access) hands out DNS `192.168.50.155` and `1.1.1.1` (`ipconfig getpacket en0` → `domain_name_server`). `1.1.1.1` lacks the wildcard and answers `dev.furyhawk.lol` with the public `101.100.160.113`; change OPNsense DHCPv4 LAN DNS servers to `192.168.50.155, 192.168.50.240`.
- `pihole status` / `pihole -v` warn that `pihole.toml` is unreadable without `sudo`; use `sudo pihole ...` for full output.

Pi-hole probes:

```bash
ssh user@pi.local 'pihole status && pihole -v'
ssh user@pi.local 'sudo pihole-FTL --config misc.etc_dnsmasq_d'
ssh user@pi.local 'sudo cat /etc/dnsmasq.d/99-cloudy.conf'
dig +short app.dev.furyhawk.lol @192.168.50.155
dig +short app.dev.furyhawk.lol @192.168.50.240
dig +short cloud.furyhawk.lol @192.168.50.155
dig +short cloud.furyhawk.lol @192.168.50.240
dig AAAA app.dev.furyhawk.lol @192.168.50.155
dig @192.168.50.155 example.com
```

## Converting a new Compose file

To convert a local `docker-compose.yml` into a deployable stack, follow [compose-to-swarm](../compose-to-swarm/SKILL.md) first, then use this skill to validate and deploy it on the host.

## Deploying a changed stack file

Copy the edited file to the host checkout, then deploy with the stack environment sourced:

```bash
COPYFILE_DISABLE=1 tar cf - swarm/<stack>.yml | ssh root@192.168.50.250 'tar xf - -C /root/cloudy'
ssh root@192.168.50.250 'cd /root/cloudy && set -a && . swarm/env/common.env && . swarm/env/prod.env && set +a && docker stack deploy --with-registry-auth --compose-file swarm/<stack>.yml <stack>'
```

For stack files changed in the repo that are already copied to `/root/cloudy/swarm/`, note validation: `cd /root/cloudy && set -a && . swarm/env/common.env && . swarm/env/prod.env && set +a && docker stack config --compose-file swarm/<stack>.yml >/dev/null`.

The makefile automates the same flow over SSH (works from the Mac without a local Docker CLI):

```bash
make validate-stack STACK=<stack> ENV=prod SWARM_HOST=root@192.168.50.250
make update-stack STACK=<stack> ENV=prod SWARM_HOST=root@192.168.50.250
make deploy-<stack> ENV=prod SWARM_HOST=root@192.168.50.250
make status SWARM_HOST=root@192.168.50.250
make logs STACK=<stack> SERVICE=<service> SINCE=10m SWARM_HOST=root@192.168.50.250
make update-service STACK=<stack> SERVICE=<service> SWARM_HOST=root@192.168.50.250
make rollback-service STACK=<stack> SERVICE=<service> SWARM_HOST=root@192.168.50.250
make scale-service STACK=<stack> SERVICE=<service> REPLICAS=0 SWARM_HOST=root@192.168.50.250
make backup-path BACKUP_PATH=/mnt/data/<dir> SWARM_HOST=root@192.168.50.250
make repair-swarm-dns SWARM_HOST=root@192.168.50.250
```

Deploy/update targets deploy the current working tree and validate `docker stack config` first; `PULL=1` opts into `git pull`, `PRUNE=1` adds `--prune`. Copy env files with `make sync-env ENV=prod SWARM_HOST=root@192.168.50.250` if the host checkout does not have them yet.

`make repair-swarm-dns` (add `DRY_RUN=1` to report only) detects services whose `tasks.<service>` DNS records are missing from overlay networks and force-updates them to republish endpoints (workaround for `moby/moby#53141`). It is installed on `cloudy-prod-01` as `/usr/local/sbin/repair-swarm-dns.sh` and run by `repair-swarm-dns.timer` 2 minutes after boot and every 10 minutes. Docker config changes in `ansible/Playbooks/proxmox-lxc.yml` restart nodes serially (workers first) and wait for node Ready plus full service convergence before moving on.

## Production migration notes (completed)

- Full after-action report & production maintenance guide: [production-migration-after-action-report.md](../../../plan/production-migration-after-action-report.md)
- Public entrypoint is unchanged at the firewall level: OPNsense (`192.168.50.1`) DNATs ports 80/443/25/587/993/995/1883/8083/8084 (and stale app-port rules) to `192.168.50.220`. That IP is now an extra interface on `cloudy-prod-01`, so production cutover needed no router change. Public DNS `*.furyhawk.lol` still resolves to `101.100.160.113`; the WAN path was verified for all stack hostnames after cutover.
- Swarm VIP/IPVS is broken inside unprivileged Proxmox LXCs (`docker service` logs `failed to create a new service for vip ... operation not permitted`, even with `ip_vs` modules loaded on the Proxmox hosts). **Do not use single-label service names or VIPs for container-to-container hosts.** Use `tasks.<service>` DNS names instead, e.g. `tasks.postgres_db` in `prod.env` (`DATABASE__HOSTNAME`, `AUTHENTIK_POSTGRESQL__HOST`), `tasks.docmost_redis` in `docmost.yml`, `tasks.nextcloud_db`/`tasks.nextcloud_redis` in `nextcloud.yml` and in the migrated Nextcloud `config/config.php`, `tasks.openwebui_chromadb`/`tasks.openwebui_ollama` in `openwebui.yml`. `tasks.<alias>` only resolves when both services share an overlay network (e.g. `authentik-worker` was added to `traefik-public` so it can resolve `tasks.postgres_db`).
- Do **not** leave a search domain on the LXCs (`search furyhawk.lol` / `dev.furyhawk.lol`): Docker's embedded DNS falls back to the host search domain for single-label names, and the public `*.furyhawk.lol` wildcard resolves them to the WAN IP. `pct set <vmid> --delete searchdomain` and remove `search` from `/etc/resolv.conf`; restart Docker to propagate `/etc/resolv.conf` to existing task containers.
- Migrated prod configs that carry fixes: `/mnt/data/config/conf.php` uses `pgsql:host=tasks.postgres_db` for PrivateBin; `/mnt/data/prometheus/prometheus.yml` scrapes `tasks.core_traefik:8082`; `/var/lib/docker/volumes/nextcloud_nextcloud/_data/config/config.php` uses `tasks.nextcloud_db` + `tasks.nextcloud_redis`; `/mnt/data/traefik/acme.json` holds all 70 certs (0600).
- Prod data locations: `/mnt/data` is CephFS (`/mnt/pve/cephfs/cloudy-prod` on `dc00`); app state is stored on shared bind mounts under `/mnt/data/<volume-name>` (migrated from all stateful Docker named volumes) and stateful services remain pinned to `node.labels.data == true` (manager). CIFS media is the shared `media` storage (`/mnt/pve/media`, active on `dc00`/`dc09`/`dc10`) mounted as `/var/media` in both CTs (`mp1`, `shared=1`).
- Cutover/rollback record: old CT 906 Docker was stopped, CT 250/251 Docker stopped, final `rsync -aHAX --numeric-ids --delete` of `/mnt/data` (excluding `/traefik/`, `/config/conf.php`, `/prometheus/prometheus.yml`) and all 21 shared named volumes (excluding nextcloud `config/config.php`) ran from CT 250 → old CT 906, then CT 906 was shut down and `onboot=0`, CT 250 got `net1 name=eth1,bridge=vmbr0,ip=192.168.50.220/24,type=veth` and was restarted, and CT 251 Docker started. Rollback: stop CT 250, `pct set 250 --delete net1`, start CT 906 (`pct set 906 --onboot 1 && pct start 906`); old data is intact on CT 906. The old stack/env on CT 906 remains valid for this.
- Post-cutover verification: all 53 hostnames match pre-cutover HTTP status through both `--resolve ...:443:192.168.50.220` and the WAN IP `101.100.160.113`; Nextcloud `occ status` installed/version 35.0.4.3/no DB upgrade; Authentik server/worker 1/1; Prometheus targets up; `services_api_server` receiving MQTT sensor POSTs and writing Postgres.
- Swarm labels/constraints (live): unused node labels (`edge`, `role`, `searxng.redis`, `searxng.searxng_data`) and redundant constraints (Portainer's `node.role == manager`) were removed. Only `data` and the volume-specific labels pin stateful services; `traefik-public.traefik-public-certificates` pins the edge. `monitoring_blackbox-exporter` is intentionally pinned to `node.role == manager` so its probes run from the same node as the edge and avoid cross-node latency.
- Swarm hardening (live): every prod stack defines `x-swarm-update` (`update_config` stop-first/parallelism 1/failure_action rollback + `rollback_config`); update-policy-only deploys do not restart tasks. `services_api_server` waits for `tasks.postgres_db:5432` via `/dev/tcp` before running `init.sh` and has a `/` healthcheck. Monitoring runs `monitoring_blackbox-exporter` with 14 HTTPS/TLS probes + a Postgres TCP probe, plus `monitoring_node-exporter` (global, 2 tasks) discovered through `monitoring_socket-proxy` alongside `prometheus`/`traefik`/`crowdsec` (20 targets up, 30s scrape interval); configs are `/mnt/data/prometheus/prometheus.yml` and `/mnt/data/prometheus/blackbox.yml`, reload Prometheus with `wget -qO- --post-data="" http://127.0.0.1:9090/-/reload` inside the container. Synthetic probes use `https://` targets with `follow_redirects: false`, a 10s blackbox timeout and 15s scrape timeout, and resolve via the LAN Pi-holes (`dns: 192.168.50.155, 192.168.50.240`) so they hit the local edge instead of hairpinning through the WAN NAT. Grafana provisioned dashboards live in `/mnt/data/grafana/dashboards` (`prometheus-overview`, `crowdsec-overview`, `traefik-overview`, `server-health`). Prometheus runs with `--log.level=${PROMETHEUS_LOG_LEVEL:-debug}` and debug-level container logs in the `monitoring` stack.
- `swarm/nextcloud.yml` sets `hostname: nextcloud` (not `cloud.${DOMAIN}`): the Traefik labels already route `cloud.furyhawk.lol`, and a trailing `cloud.*` container hostname makes Docker overlay DNS resolve `cloud.furyhawk.lol` to the Nextcloud task IP for every container on `traefik-public`, breaking Blackbox probes.
- RustFS on CephFS (`/mnt/data/services_rustfs_data`) needs throttled background maintenance: `swarm/services.yml` sets `RUSTFS_SCANNER_SPEED=slowest`, 6h cycle, 1800s runtime cap, concurrency 1, 100 IOPS / 8 MiB/s scanner budget, mount-usage capacity stats, `nofile=65536`, and stdout-only logs. Without these, capacity scans time out and the scanner sustains ~50% CPU and high CephFS iowait.
- `monitoring_prometheus` publishes 9090 via ingress; unprivileged LXC ingress published ports are unreliable, but Prometheus is reached through Traefik at `https://prometheus.furyhawk.lol` (`admin-auth@swarm`). Promtail/etc are not part of this migration.
- `any` (any-sync) needs the one-off `make init-any` host bootstrap before its first deploy: it builds `any-sync-init:local`, writes generated configs to `/mnt/data/any_config/etc` and keeps the network ID/node keys in `/mnt/data/any_storage/docker-generateconfig`. Publish a new coordinator network-config epoch by deleting `/mnt/data/any_storage/networkStore/any-sync-coordinator/.network-conf-applied` and force-updating `any_any-sync-coordinator`. Bot account state is `/mnt/data/any_storage/anytype-cli`; the CLI API is `https://any-api.furyhawk.lol` (port 31012, API-key auth). The browser client is `https://any.furyhawk.lol` (locally built `anytype-web:local` from `make build-anytype-web`; middleware data in `/mnt/data/any_storage/anytype-web`, uploads in `anytype-web-uploads`); its helpers are `anytypeHelper` (loopback 31008 gRPC-Web) proxied by `server.mjs` on 8080. `any.furyhawk.lol` is behind `authentik-fwd@file` (the web client and `/client.yml` share one helper vault; any-sync itself has no user registry or admin panel — space membership is managed in-app by space admins).

## Deploying core to the dev edge (no Docker CLI on this Mac)

Copy the stack file and env files into the CT, deploy there, then remove the copied secrets:

```bash
scp swarm/core.yml swarm/env/common.env swarm/env/dev.env root@192.168.50.241:/tmp/
ssh root@192.168.50.241 'mkdir -p /tmp/cloudy-deploy && mv /tmp/core.yml /tmp/common.env /tmp/dev.env /tmp/cloudy-deploy/ && cd /tmp/cloudy-deploy && set -a && . ./common.env && . ./dev.env && set +a && docker stack deploy --compose-file core.yml core --detach; rm -rf /tmp/cloudy-deploy'
```

Traefik notes for this edge:

- `docker service update --force core_traefik` blocks until convergence; use `--detach=false` sparingly or scale `core_traefik=0/1` when editing `acme.json`.
- Healthcheck must be `["CMD", "/usr/local/bin/traefik", "healthcheck", "--ping"]`; `/traefik` does not exist in `traefik:v3.8.3`, so a bad path makes the service unhealthy and Swarm rolls the update back.
- Namecheap DNS-01 throttles: one challenge per host with whole-zone `setHosts`; never load `swarm/traefik/services.yml` (many prod routers) onto the dev edge.
- TLS is env-driven: `swarm/env/dev.env` uses `ACME_DNSCHALLENGE=true` + `ACME_DNS_PROVIDER=namecheap` with the Namecheap API credentials. `dev.env` is gitignored and holds real secrets.
- `https://dashboard.dev.furyhawk.lol` → `401` (basic auth `USERNAME`/`HASHED_PASSWORD`), `http://` → `301` to HTTPS.

## Common probes

```bash
ssh root@192.168.50.250 'docker service ls | grep -i <name>'
ssh root@192.168.50.250 'docker service ps <stack>_<service> --no-trunc'
ssh root@192.168.50.250 'docker service logs --since 10m <stack>_<service>'
ssh root@192.168.50.250 'docker service inspect <stack>_<service> --format "{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}"'
ssh root@192.168.50.250 'docker service scale <stack>_<service>=0' # temporary stop; restore to 1 after maintenance
```

`docker service logs` includes logs from old failed tasks. Use `--since` to filter recent output, or remove stale exited task containers so old errors stop appearing:

```bash
ssh root@192.168.50.250 'docker ps -a --filter "label=com.docker.swarm.service.name=<stack>_<service>"'
ssh root@192.168.50.250 'docker rm <exited-container-id>'
```

## Inspecting volume data

Mount the named volume into an Alpine container on the host:

```bash
ssh root@192.168.50.250 'docker run --rm -v <volume>:/data alpine:latest ls -la /data'
```

For SQLite data, add sqlite in the throwaway container:

```bash
ssh root@192.168.50.250 'docker run --rm -v <volume>:/data alpine:latest sh -c "apk add --no-cache sqlite && sqlite3 /data/path/to/file.sqlite .tables"'
```

## Wekan / FerretDB

- Stack `wekan` has services `wekan_ferretdb` and `wekan_wekan`.
- FerretDB SQLite data lives in volume `wekan_ferretdb_data` at `/data/files/db/wekan.sqlite`; the binary is cached at `/data/bin/ferretdb`.
- Back up `wekan.sqlite` and `config.sqlite` in the volume before any FerretDB upgrade.
- FerretDB includes a built-in `mongosh`:

```bash
ssh root@192.168.50.250 'docker run --rm --network wekan_wekan -v wekan_ferretdb_data:/data:ro alpine:latest /data/bin/ferretdb mongosh --quiet --host tasks.wekan_ferretdb --port 27017 wekan --eval "printjson(db.users.getIndexes())"'
```

- New FerretDB releases upgrade SQLite index formats on startup. Legacy WeKan account unique indexes lost `sparse`; without restoration FerretDB crash-loops with `DuplicateKey` on `services.email.verificationTokens.token_1`. `swarm/wekan.yml` sets `FERRETDB_SQLITE_LEGACY_SPARSE_UNIQUE` to the 19 WeKan account index fields for this.
- That variable only restores unique indexes. The 5 non-unique account sparse indexes (`services.resume.haveLoginTokensToDelete_1`, `services.resume.loginTokens.when_1`, `services.password.reset.when_1`, `services.password.enroll.when_1`, `services.email.verificationTokens.when_1`) may need to be dropped and recreated with `sparse: true` via `mongosh` if WeKan fails with `IndexOptionsConflict`.
- Start services with `replicas: 1`; if a temporary scale-to-0 was used, check `docker service ls` shows `1/1` afterwards.

### Resetting WeKan data

To wipe WeKan and start from a fresh database, back up both volumes first, then remove the stack and volumes before redeploying:

```bash
ssh root@192.168.50.250 'ts=$(date +%Y%m%d-%H%M%S); mkdir -p ~/backups/wekan-$ts; docker run --rm -v wekan_ferretdb_data:/data:ro -v /root/backups/wekan-$ts:/backup alpine:latest tar czf /backup/wekan_ferretdb_data.tgz -C /data .; docker run --rm -v wekan_wekan_data:/data:ro -v /root/backups/wekan-$ts:/backup alpine:latest tar czf /backup/wekan_wekan_data.tgz -C /data .'
ssh root@192.168.50.250 'docker stack rm wekan; sleep 10; docker volume rm wekan_ferretdb_data wekan_wekan_data'
ssh root@192.168.50.250 'cd /root/cloudy && set -a && . swarm/env/common.env && . swarm/env/prod.env && set +a && docker stack deploy --compose-file swarm/wekan.yml wekan'
```

A fresh database creates all account indexes with the correct `sparse` flags, so the legacy index migration workaround is not needed for it.

## Repository checks and routing boundaries

- Before deploying stack/Traefik edits, run `make check` locally (or the focused `scripts/check/*` commands). `make preflight` checks for legacy IPs and env-file permissions.
- `swarm/traefik/services.yml` is the file-provider config for LAN hosts outside Swarm only; Swarm-hosted routes belong in stack labels. `swarm/traefik/dev_services.yml` must stay empty of `certResolver: le` routes.
- Traefik uses only the Docker Swarm provider (with the `traefik.constraint-label=traefik-public` constraint); services without that label are not exposed.
- `scripts/backup.sh` backs up config/acme/env paths with checksums and `scripts/restore.sh <archive> --verify` verifies into a temp directory. Use CephFS snapshots/explicit `--path` for the large `/mnt/data` trees and take logical DB dumps.
- Standalone `grafana`/`prometheus`, `swarmpit`, `swarmprom`, `registry` and old Compose/Ansible/cluster files are in `archive/`; do not deploy them.
