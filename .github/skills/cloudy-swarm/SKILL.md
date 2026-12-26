---
name: cloudy-swarm
description: Inspect, debug, and deploy this repository's Docker Swarm stacks on the live host over SSH. Use when asked to check services, logs, health, container data, or deploy/update stacks on cloudy.
---

# Cloudy Swarm Host

This Mac has no Docker CLI. The live Docker Swarm runs on `cloudy.local` (`192.168.50.220`, user `user`) and is managed over SSH. That host is LXC `906` (`swarm`) on Proxmox node `dc10`.

## Connection and layout

- SSH into the Swarm host: `ssh cloudy.local`
- SSH into the Proxmox host: `ssh root@dc10.lan` (`dc10`, `192.168.50.211`)
- SSH into the Pi-hole DNS host: `ssh user@pi.local` (`192.168.50.155`; key auth works, and `user` has passwordless sudo).
- Repository checkout on the host: `~/cloudy`
- Stack interpolation environment: `~/cloudy/swarm/.env`
- Host `/var/lib/docker` requires root, so use throwaway containers to read volumes and databases.
- No temporary files or helpers need to stay on the host after debugging.

## Proxmox and Ceph layout

- Proxmox cluster `norfolk` (quorate): `dc00` `192.168.50.210`, `dc09` `192.168.50.209`, `dc10` `192.168.50.211`.
- Storages (`pvesm status`): `ceph_pool` (RBD, content `images,rootdir` — the default rootfs storage), `cephfs` (CephFS, mounted at `/mnt/pve/cephfs`, content `backup,iso,vztmpl,snippets`), `local` (dir: templates/ISO/backup), `local-lvm` (lvmthin on `dc00` and `dc10` only).
- Ceph: 3 MONs (`dc00`, `dc09`, `dc10`), active MGR and MDS on `dc10`, 5 OSDs (3 on `dc10`, 1 on `dc00`, 1 on `dc09`). `ceph -s` currently reports `HEALTH_WARN` (insecure key types, older daemons). CRUSH rule `replicated_rule` chooses by host; `ceph_pool` is size 2 / min_size 2.
- CephFS storage `cephfs` is registered cluster-wide (`pvesm add cephfs cephfs --content backup,snippets,vztmpl,iso --fs-name cephfs`) and active on `dc10`; `/mnt/pve/cephfs/cloudy-dev` exists, owned `100000:100000` for the unprivileged LXC idmap.
- LXC `906` (`swarm`, running on `dc10`, `192.168.50.220`): Alpine, unprivileged, 6 cores / 23 GiB RAM, rootfs `ceph_pool:vm-906-disk-0` (258G), `mp1: /mnt/media` (CIFS share at `/var/media`).
- LXC `241` (`cloudy-dev-01`, running on `dc10`, `192.168.50.241`): Debian 12, unprivileged, `nesting=1,keyctl=1`, 4 cores / 12 GiB, rootfs `ceph_pool:vm-241-disk-0` (64G), `mp0: /mnt/pve/cephfs/cloudy-dev` → `/mnt/data` (CephFS). Bootstrapped: Docker 29.10.2, Swarm leader, labels `edge=true`, `role=manager`, `traefik-public.traefik-public-certificates=true`, `/mnt/data/traefik/acme.json` (0600). Stack `core` is deployed: `core_traefik` 1/1 healthy (traefik:v3.8.3), `core_cronjob` 1/1, `core_gantry` 0/0; the core stack created the `traefik-public` overlay network. Postfix is disabled in the CT (it held port 25 and blocked Traefik's host-mode port 25). The edge dynamic config is `swarm/traefik/dev_services.yml` copied to `/mnt/data/config/traefik/services.yml` — deliberately empty so Traefik does not trigger Namecheap DNS-01 for every prod router. `acme.json` holds a valid Let's Encrypt cert for `dashboard.dev.furyhawk.lol` (issued via Namecheap DNS-01) and nothing else.
- LXC `240` (`pihole`, running on `dc10`, `192.168.50.240`): Debian 12, unprivileged, 1 core / 1 GiB, rootfs `ceph_pool:vm-240-disk-0` (8G); secondary Pi-hole v6 resolver.
- LXC `105` (`nfs`, stopped on `dc10`, `192.168.50.225`): rootfs `ceph_pool:vm-105-disk-0`.

Proxmox probes (read-only):

```bash
ssh root@dc10.lan 'pct list'
ssh root@dc10.lan 'pct config 906'
ssh root@dc10.lan 'pct exec 906 -- docker service ls'
ssh root@dc10.lan 'pvesm status'
ssh root@dc10.lan 'ceph -s && ceph osd tree'
ssh root@dc10.lan 'pvesh get /cluster/status'
```

Provisioning LXCs for the migration uses the same SSH target:

```bash
PVE_HOST=root@dc10.lan ./scripts/create-lxc-proxmox.sh --dev
```

The script defaults to `DISK_STORAGE=ceph_pool`; `/mnt/data` expects a mounted CephFS under `/mnt/pve/...` (register CephFS as a Proxmox storage first, or override `DATA_PATH`).

## Pi-hole DNS host

- `pi.local` is `192.168.50.155` (hostname `pi`), Debian 13 trixie, Pi-hole v6 (Core v6.7, Web v6.6.2, FTL v6.9.1); standalone, not in Swarm. Its UI is routed at `pihole.furyhawk.lol` via `swarm/traefik/services.yml`.
- The dev wildcard is configured: `/etc/dnsmasq.d/99-cloudy.conf` holds `address=/dev.furyhawk.lol/192.168.50.241` + `local=/dev.furyhawk.lol/`, and `/etc/pihole/pihole.toml` has `misc.etc_dnsmasq_d = true` (set via `pihole-FTL --config misc.etc_dnsmasq_d true`). `listeningMode = "LOCAL"`. Resolves apex, subdomains, and deep names (`app.dev.furyhawk.lol`, `foo.bar.dev...` → `192.168.50.241`), AAAA is NODATA, other zones forward upstream.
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
dig AAAA app.dev.furyhawk.lol @192.168.50.155
dig @192.168.50.155 example.com
```

## Deploying a changed stack file

Copy the edited file to the host checkout, then deploy with the stack environment sourced:

```bash
scp swarm/<stack>.yml cloudy.local:~/cloudy/swarm/<stack>.yml
ssh cloudy.local 'cd ~/cloudy && set -a && . ./swarm/.env && set +a && docker stack deploy --compose-file ./swarm/<stack>.yml <stack>'
```

Do not use `make deploy-<stack>` for an uncommitted edit: it runs `git pull` first.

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
ssh cloudy.local 'docker service ls | grep -i <name>'
ssh cloudy.local 'docker service ps <stack>_<service> --no-trunc'
ssh cloudy.local 'docker service logs --since 10m <stack>_<service>'
ssh cloudy.local 'docker service inspect <stack>_<service> --format "{{range .Spec.TaskTemplate.ContainerSpec.Env}}{{println .}}{{end}}"'
ssh cloudy.local 'docker service scale <stack>_<service>=0' # temporary stop; restore to 1 after maintenance
```

`docker service logs` includes logs from old failed tasks. Use `--since` to filter recent output, or remove stale exited task containers so old errors stop appearing:

```bash
ssh cloudy.local 'docker ps -a --filter "label=com.docker.swarm.service.name=<stack>_<service>"'
ssh cloudy.local 'docker rm <exited-container-id>'
```

## Inspecting volume data

Mount the named volume into an Alpine container on the host:

```bash
ssh cloudy.local 'docker run --rm -v <volume>:/data alpine:latest ls -la /data'
```

For SQLite data, add sqlite in the throwaway container:

```bash
ssh cloudy.local 'docker run --rm -v <volume>:/data alpine:latest sh -c "apk add --no-cache sqlite && sqlite3 /data/path/to/file.sqlite .tables"'
```

## Wekan / FerretDB

- Stack `wekan` has services `wekan_ferretdb` and `wekan_wekan`.
- FerretDB SQLite data lives in volume `wekan_ferretdb_data` at `/data/files/db/wekan.sqlite`; the binary is cached at `/data/bin/ferretdb`.
- Back up `wekan.sqlite` and `config.sqlite` in the volume before any FerretDB upgrade.
- FerretDB includes a built-in `mongosh`:

```bash
ssh cloudy.local 'docker run --rm --network wekan_wekan -v wekan_ferretdb_data:/data:ro alpine:latest /data/bin/ferretdb mongosh --quiet --host tasks.wekan_ferretdb --port 27017 wekan --eval "printjson(db.users.getIndexes())"'
```

- New FerretDB releases upgrade SQLite index formats on startup. Legacy WeKan account unique indexes lost `sparse`; without restoration FerretDB crash-loops with `DuplicateKey` on `services.email.verificationTokens.token_1`. `swarm/wekan.yml` sets `FERRETDB_SQLITE_LEGACY_SPARSE_UNIQUE` to the 19 WeKan account index fields for this.
- That variable only restores unique indexes. The 5 non-unique account sparse indexes (`services.resume.haveLoginTokensToDelete_1`, `services.resume.loginTokens.when_1`, `services.password.reset.when_1`, `services.password.enroll.when_1`, `services.email.verificationTokens.when_1`) may need to be dropped and recreated with `sparse: true` via `mongosh` if WeKan fails with `IndexOptionsConflict`.
- Start services with `replicas: 1`; if a temporary scale-to-0 was used, check `docker service ls` shows `1/1` afterwards.

### Resetting WeKan data

To wipe WeKan and start from a fresh database, back up both volumes first, then remove the stack and volumes before redeploying:

```bash
ssh cloudy.local 'ts=$(date +%Y%m%d-%H%M%S); mkdir -p ~/backups/wekan-$ts; docker run --rm -v wekan_ferretdb_data:/data:ro -v /home/user/backups/wekan-$ts:/backup alpine:latest tar czf /backup/wekan_ferretdb_data.tgz -C /data .; docker run --rm -v wekan_wekan_data:/data:ro -v /home/user/backups/wekan-$ts:/backup alpine:latest tar czf /backup/wekan_wekan_data.tgz -C /data .'
ssh cloudy.local 'docker stack rm wekan; sleep 10; docker volume rm wekan_ferretdb_data wekan_wekan_data'
ssh cloudy.local 'cd ~/cloudy && set -a && . ./swarm/.env && set +a && docker stack deploy --compose-file ./swarm/wekan.yml wekan'
```

A fresh database creates all account indexes with the correct `sparse` flags, so the legacy index migration workaround is not needed for it.
