# Production Migration After-Action Report & Maintenance Guide

- **Date:** 2026-12-26
- **Scope:** Migrate the production Docker Swarm from legacy LXC `906` (`cloudy.local`, `192.168.50.220`, `dc10`) to Proxmox LXCs `cloudy-prod-01` (250, `192.168.50.250`) and `cloudy-prod-02` (251, `192.168.50.251`) on `dc00`, using Ceph RBD rootfs and CephFS `/mnt/data`.
- **Source plan:** [plan-proxmox-lxc.prompt.md](plan-proxmox-lxc.prompt.md)
- **Operator reference:** [cloudy-swarm SKILL.md](../.github/skills/cloudy-swarm/SKILL.md)

## 1. Executive summary

Production was migrated successfully with approximately **4 minutes of public downtime**. All 18 stacks are deployed and converged, and all **53 application hostnames** return the same HTTP status through both the legacy `192.168.50.220` path and the public WAN IP as they did before cutover.

Post-migration Swarm hardening is also live: all production stacks carry a standard `update_config` + `rollback_config` policy, `services_api_server` waits for Postgres before running migrations and has a healthcheck, and the monitoring stack now runs a blackbox exporter with 18 green Prometheus targets (3 service scrapes + 14 HTTP probes + 1 Postgres TCP probe).

Cutover did not require an OPNsense change: after stopping old LXC `906` and doing the final data sync, `192.168.50.220` was added as `net1` (`eth1`) on CT `250`. The existing OPNsense DNAT rules therefore reach the new Traefik edge unchanged. Old LXC `906` is stopped with `onboot=0` and retains the old data for rollback.

The most important technical discovery was that **Docker Swarm VIP/IPVS does not work inside unprivileged Proxmox LXCs** (`operation not permitted` when creating IPVS services). Production internal service names now use `tasks.<service>` DNS instead of single-label service VIPs. The second major DNS discovery was that leaving an LXC search domain (e.g. `search furyhawk.lol`) causes single-label lookups to fall through to the public `*.furyhawk.lol` wildcard and resolve to the WAN IP. Search domains are now removed and disabled by default in the provisioning script.

## 2. Final production state

| Item | Value |
| --- | --- |
| Swarm manager / edge | `cloudy-prod-01`, LXC `250` on `dc00`, `192.168.50.250` + `192.168.50.220` alias (`net1`/`eth1`) |
| Swarm worker | `cloudy-prod-02`, LXC `251` on `dc00`, `192.168.50.251` |
| Swarm | 2 nodes, both `Ready`; manager is leader; Docker `29.10.2` |
| Prod `/mnt/data` | CephFS `cephfs`, host path `/mnt/pve/cephfs/cloudy-prod`, mounted as `/mnt/data` |
| Prod media | `mp1: /mnt/media` on both CTs → `/var/media` (shared CIFS) |
| Prod stacks | 18: `apps`, `authentik`, `cinder`, `core`, `crowdsec`, `docmost`, `emqx`, `forgejo`, `homeassistant`, `monitoring` (file `swarm/prometheus-grafana.yml`), `nextcloud`, `nodepad`, `openwebui`, `portainer`, `searxng`, `secondary`, `services`, `wekan` |
| Stateful placement | Stateful volumes are on CT `250`'s RBD rootfs; services are pinned to `node.labels.data == true` or their existing specific labels |
| Swarm deploy policy | Every prod stack defines `x-swarm-update` (`update_config`: parallelism 1, delay 10s, stop-first, `failure_action: rollback`, monitor 30s; `rollback_config`: parallelism 1, delay 5s, stop-first); live on all stacks |
| Swarm node labels | Manager: `data=true`, `traefik-public.traefik-public-certificates=true`, and per-volume labels (`postgres.postgres_data`, `jellyfin.jellyfin_config`, `open_webui.open_webui`, `portainer.portainer-data`); worker has no custom labels. Unused `edge`/`role`/`searxng.*` labels and redundant Portainer/Blackbox manager constraints were removed. `docmost.docmost_redis_data` was dropped when Docmost Redis moved from its named volume to `/mnt/data/docmost_redis_data` |
| Monitoring probes | `monitoring_blackbox-exporter` probes 14 HTTP endpoints + `tasks.services_postgres_db:5432`; Prometheus config `/mnt/data/prometheus/prometheus.yml`, modules `/mnt/data/prometheus/blackbox.yml`; 18 targets up |
| Traefik edge | `core_traefik` `traefik:v3.8.3`, host-mode ports `25, 80, 443, 587, 993, 995, 1883, 8033, 8082, 8083, 8084`; `/mnt/data/traefik/acme.json` has 70 valid certs (`0600`) |
| LAN DNS (split-horizon) | Both Pi-holes (`.155`, `.240`): `dev.furyhawk.lol` → `192.168.50.241`; production zone `furyhawk.lol` (apex + subdomains) → `192.168.50.250` |
| Legacy host | LXC `906` (`dc10`, `192.168.50.220` configured but stopped), `onboot=0`, kept for rollback |
| Current CT 250 usage | 147G used / 252G rootfs (~94G free), 2.7G used RAM of 8G |
| Current CT 251 usage | 17G used / 79G rootfs (~58G free), 3.3G used RAM of 8G |
| CephFS usage | 11G used of 2.2T (fast iteration; data is in `/mnt/data` only, not Docker data-root) |
| Ceph health | `HEALTH_WARN`: insecure key types enabled and older daemons running; all 3 MONs in quorum, 5/5 OSDs up, 97 PGs active+clean |

## 3. What went well

- **IaC-first provisioning worked.** `scripts/create-lxc-proxmox.sh` and `ansible/inventory/prod.yml` created repeatable LXCs with Ceph RBD rootfs, CephFS `/mnt/data`, CIFS `/var/media`, Docker Swarm, labels, and Postfix disabled.
- **Ceph storage choice was validated.** RBD rootfs covers Docker named volumes and snapshots; CephFS shares `/mnt/data` across nodes and makes redeploys/moves independent of a single host disk.
- **Pre-seeding `acme.json` prevented a certificate storm.** The 70 existing certs were preserved and reused; Traefik renewed only near-expiry certs via DNS-01 without re-issuing everything.
- **Pre-warming the final copy reduced downtime.** A warm-up `rsync` ran while the old host was still live; after stopping Docker on both sides, the final delta sync finished in about 3 minutes (`/mnt/data` 1s, `jellyfin_config` 69s, `rustfs_data` 37s, `nextcloud_nextcloud` 68s; other 20 volumes mostly 0-3s).
- **Cutover without firewall access.** Reusing `.220` as a secondary IP on CT `250` avoided needing OPNsense API/SSH access and avoided touching the public DNS record.
- **Verification was byte-for-byte comparable.** The same 53-hostname matrix was run against old and new before cutover and against `.220` and the WAN IP after cutover; every status matched.
- **Rollback was preserved.** Old CT `906` was stopped, not destroyed; old data, old stacks, and old env remain intact.

## 4. What went wrong, root causes, and improvements

| Issue | Impact | Root cause | Fix applied | Prevention / future improvement |
| --- | --- | --- | --- | --- |
| Plan assumed basic Ceph layout | Plan and script needed corrections before provisioning | Real cluster has `ceph_pool` RBD + unregistered CephFS; CephFS path needs `100000:100000` ownership for unprivileged CTs | Registered `cephfs`, chowned `/mnt/pve/cephfs/cloudy-{dev,prod}`, updated plan/script/README | Keep a cluster preflight in the provisioning script/runbook (`pvesm status`, `ceph -s`, CephFS mount check) |
| Pi-hole v6 ignored `/etc/dnsmasq.d` | Wildcard dev DNS did not apply initially | Pi-hole v6 requires `misc.etc_dnsmasq_d = true`; correct drop-in path is `/etc/dnsmasq.d`, not `/etc/pihole/dnsmasq.d` | Playbook enables `misc.etc_dnsmasq_d` via `pihole-FTL --config`, sets upstreams, writes `/etc/dnsmasq.d/99-cloudy.conf` | Keep the playbook as source of truth; add a clean-host test of `make pihole` |
| Debian LXC template Postfix held port 25 | Traefik host-mode port 25 failed to bind | Template ships Postfix listening on `:25` | Bootstrap task disables Postfix | Already in bootstrap; include port 25 check in LXC acceptance test |
| Traefik healthcheck path was wrong | Core stack service was unhealthy and rolled back | `/traefik` does not exist in `traefik:v3.8.3` | Healthcheck uses `/usr/local/bin/traefik healthcheck --ping` | Keep healthcheck path tied to pinned image version; test after every Traefik upgrade |
| Dev edge loaded prod dynamic config | Namecheap DNS-01 flooded (`setHosts` 405 / rate limits) | `swarm/traefik/services.yml` contains many prod routers; dev edge requested all certs at startup | Added empty `swarm/traefik/dev_services.yml` and `traefik_dynamic_config_file`; pruned dev `acme.json` to the dev cert | Never reuse prod dynamic router file on dev; consider separate ACME account or wildcard cert |
| Swarm VIP/IPVS failed in unprivileged LXCs | Single-label service connections failed (`connection refused` on VIPs; swarm logs `operation not permitted`) | Docker IPVS service creation requires kernel/netns capabilities not granted in unprivileged LXC; loading `ip_vs` modules on Proxmox hosts did not fix it | Switched all internal hostnames to `tasks.<service>` DNS (e.g. `tasks.postgres_db`, `tasks.nextcloud_db`, `tasks.nextcloud_redis`, `tasks.docmost_redis`, `tasks.openwebui_chromadb`, `tasks.openwebui_ollama`) | Document/automate rule: no single-label service hosts; if VIPs become mandatory, move edge/data to VMs or a privileged host |
| `tasks.<service>` failed for `authentik-worker` | Worker could not resolve `tasks.postgres_db` | Worker was only attached to `authentik` overlay; Postgres lives on `services_net` + `traefik-public` | Added `traefik-public` to `authentik-worker` networks | Cross-stack service dependencies must share an overlay network; check with a temp container on each network |
| LXC search domain hijacked single-label DNS | Some single-label lookups resolved to WAN IP `101.100.160.113` | Public `*.furyhawk.lol` wildcard plus `search furyhawk.lol` makes `postgres_db` resolve as `postgres_db.furyhawk.lol` | Removed `searchdomain` from CT configs, removed `search` from `/etc/resolv.conf`, restarted Docker | Provisioner no longer sets a search domain; add a post-bootstrap assertion that `search` is absent in `/etc/resolv.conf` and container resolv.conf |
| Migrated config files still had old IP / single-label hosts | PrivateBin, Nextcloud, Prometheus failed until corrected | Data copied from old host contained `192.168.50.220` and `db`/`redis`/VIP references | Updated `conf.php` (`tasks.postgres_db`), Nextcloud `config.php` (`tasks.nextcloud_db`/`tasks.nextcloud_redis`), Prometheus target (`tasks.core_traefik:8082`) | Include post-restore config audit (`grep` for old IPs and single-label hosts); add a preflight script for migrated data/config |
| `nodepad:latest` was not a registry image | Service could not start on a fresh node | Image was locally built on the old prod host | `docker save | docker load` to prod manager and placed on manager | Publish locally built images to a registry (or add an explicit image-transfer step to the runbook) |
| `api_server` restarted on cold boot | One transient failed task | Swarm does not wait for `postgres_db` readiness; `tasks.postgres_db` DNS was not registered yet at container start | Swarm restarted the task; then added a `/dev/tcp` wait loop for `${DATABASE__HOSTNAME}:${DATABASE__PORT}` before `init.sh` and a Python healthcheck on `/` | Wait loop + healthcheck are now deployed; verify with a full CT 250 reboot test during the next maintenance window |
| No OPNsense API/SSH access | Could not update DNAT or DHCP option 6 from automation | Router only exposes web UI; credentials/API not available | Used `.220` alias on CT `250`; left DHCP/DNAT cleanup as manual | Add OPNsense API key to secret storage; migrate DNAT targets to `.250`; remove stale DNAT ports (`7474`, `7687`, `8000`, `8501`, `8888`, `18083`, `9099`) after confirming they are unused |
| No backup jobs or HA resources configured on Proxmox | Production currently has no tested restore path beyond old CT `906` | Migration focused on cutover; `pvesh get /cluster/backup` is empty; `ha-manager status` shows only quorum/standby | Old CT `906` kept stopped for rollback | **Priority:** configure PBS/offsite backups for CT `250`/`251` and separate CephFS `/mnt/data` snapshots; test restore; evaluate Proxmox HA (`ha-manager add ct:250`) or second edge |
| Prometheus service ingress port not listening | Raw `:9090` is unavailable on CT `250` | Docker Swarm ingress publish mode is unreliable in this unprivileged LXC environment | Prometheus is accessed through Traefik (`https://prometheus.furyhawk.lol`, basic auth) | Prefer Traefik routes; if a raw port is required, use host mode and verify binding |
| `docker system df` is slow under load | Debugging commands can hang or take minutes | Docker volume scan over large rootfs/CephFS while busy | Used targeted checks (`df`, `du` with care, per-service logs) | Avoid broad Docker scans during incidents; monitor disk usage with node metrics |

## 5. Open gaps and prioritized improvement backlog

### P0 — do first
1. **Backups and restore test.** Configure Proxmox Backup Server (or offsite `vzdump`) for CT `250` and CT `251`, and a separate backup for `/mnt/data` (CephFS). Note: `mp0` has `backup=0`, so `vzdump`/PBS does **not** include `/mnt/data`; back it up with CephFS snapshots or an offsite `restic`/`rsync`. Back up `/root/cloudy/swarm/env/prod.env`, `/mnt/data/config`, `/mnt/data/traefik/acme.json` (treat as secret), and DB dumps. Restore one service and one database to a staging path before calling the migration complete.
2. **Remove reliance on old LXC `906` after a soak period.** Keep it stopped for at least a week (or until a restore test passes), then snapshot/backup and decommission it to reclaim Ceph capacity. Never start `906` while CT `250` owns `.220`.
3. **OPNsense cleanup (manual unless API is added).** Update DHCP option 6 to `.155` + `.240`; migrate DNAT targets from `.220` to `.250` when convenient and remove stale port-forward rules; then remove the `net1` `.220` alias from CT `250` after a tested cutover.

### P1 — reliability and security
1. **Proxmox HA / topology review.** Both prod CTs are currently on `dc00`; `dc00` is the host-level SPOF. With Ceph RBD rootfs, evaluate `ha-manager add ct:250` / `ct:251` or spread CTs across hosts and verify CephFS mount behavior on failover. Keep `acme.json` single-writer.
2. **Monitoring and alerting.** Blackbox exporter now adds 14 HTTP/TLS probes and a Postgres TCP probe (18 green targets) alongside `crowdsec`, `prometheus`, and `traefik`. Still add node/cAdvisor exporters, Alertmanager/email notifications, service-down/disk/Ceph/cert-expiry alerts, and verify dashboards in Grafana.
3. **Fix Ceph `HEALTH_WARN`.** Plan upgrades for the older Ceph daemons and review insecure key-type warnings; confirm MON quorum and OSD redundancy.
4. **Secret hygiene.** `swarm/env/prod.env` and migrated config files contain plaintext credentials. Rotate weak/default secrets, restrict file ownership (`0600` for env/acme), consider SOPS/age or Docker secrets, and never commit real env files.
5. **Cold-start resilience (implemented for `api_server`).** `services_api_server` now waits for `tasks.postgres_db:5432` via a shell `/dev/tcp` loop before running `init.sh`, and has a `/` healthcheck. Verify with a full reboot of CT `250` + `251` in a maintenance window; apply the same wait pattern to any future app that migrates on startup.

### P2 — maintainability
1. **Add a post-restore/preflight config audit script** that flags `192.168.50.220`, single-label service hosts, `LOCALDOMAIN`, and search domains in stacks and migrated config files.
2. **Publish or mirror locally built images** (`nodepad:latest` and any other local builds) so a new node can start without manual `docker save | docker load`.
3. **Fix false `429` on `search.furyhawk.lol`** if it persists (SearXNG limiter/engine startup warnings were observed in logs; both old and new returned 429, so it is pre-existing).
4. **Retire obsolete stack files/variables** (`adguardhome`, legacy `local_*` Traefik files, `swarm/.env` references) only after confirming nothing still uses them.
5. **Document and test dev-edge deploy** with the same `tasks.*`/no-search-domain conventions; keep dev dynamic config separate from prod.

## 6. How to maintain the new production server

### 6.1 Access and golden rules

```bash
# Proxmox host hosting prod (dc00)
ssh root@192.168.50.210
# Prod Swarm manager (edge + stateful volumes)
ssh root@192.168.50.250
# Prod Swarm worker
ssh root@192.168.50.251
# Legacy host — keep stopped; do not start while .220 is on CT 250
ssh root@dc10.lan 'pct status 906'
```

- **Never use single-label service names or Swarm VIPs** in stack env/config. Use `tasks.<service>` names, and ensure both services share an overlay network (`traefik-public` or a dedicated common overlay).
- **No LXC search domains.** Check `pct config 250 | grep searchdomain` and container `/etc/resolv.conf` after any LXC rebuild; there must be no `search` line.
- **Docker data-root stays on RBD rootfs**, never on CephFS. Shared app data goes under `/mnt/data` via bind mounts; node-local state uses named volumes pinned to `node.labels.data == true`.
- **Edit stack files locally in git**, copy to `/root/cloudy/swarm` on CT `250`, validate with `docker stack config`, then deploy. `swarm/env/prod.env` is gitignored; keep a secure copy outside the repo.
- **Do not start legacy CT `906` while CT `250` has `192.168.50.220`.** Rollback requires stopping CT `250` and removing `net1` first.
- **Do not edit `/mnt/data/traefik/acme.json` while Traefik is writing it**; keep it `0600` and single-writer.

### 6.2 Daily / weekly / monthly checks

**Daily (or after any change):**
```bash
ssh root@192.168.50.250 '
  docker node ls
  docker service ls --format "{{.Name}} {{.Replicas}}" | awk '\''{split($2,a,"/"); if (a[1]!=a[2]) print}'\''
  docker service logs --since 10m core_traefik 2>&1 | grep -iE " ERR |error=" | tail -20
  df -h / /mnt/data
  free -h
'
```

- Check `docker service ps <stack>_<service> --no-trunc` for restarts/errors.
- Spot-check key endpoints (Nextcloud, Authentik, Docmost, Forgejo, Jellyfin, Grafana; see 6.4).
- On `dc10`/`dc00`, check `ceph -s` (health, MON quorum, OSD up/in, PG clean).

**Weekly:**
- Review `crowdsec_crowdsec` decisions/logs and Traefik access/error logs.
- Check Prometheus targets and Grafana alerts (once alerting is configured).
- Check certificate renewals in Traefik logs (`docker service logs --since 7d core_traefik | grep -i acme`) and current cert expiry; avoid manual cert work unless needed.
- Run `docker system df` only during a quiet window; inspect unused images before pruning. **Never prune volumes** without a verified backup.
- Verify both Pi-hole resolvers (`.155`, `.240`) resolve app names and forward upstream correctly.

**Monthly / maintenance window:**
- Apply Debian security updates to CT `250` and CT `251`, then restart Docker/CT in a scheduled window (see 6.5).
- Update images in dev first, then prod; test and record the image digest/tag for rollback.
- Test one restore (database or volume) from backup.
- Review Ceph health/upgrades, disk growth on CT `250` (Docker images/volumes), and clean old exited task containers only after confirming logs are no longer needed.
- Rotate credentials/secrets on a defined schedule; keep `0600` on env files and `acme.json`.

### 6.3 Deploying or updating a stack

1. Edit the stack file or env locally; run `bash -n`/YAML review; test on dev edge if applicable.
2. Copy to CT `250` and validate:
   ```bash
   cd /Users/user/projects/cloudy
   COPYFILE_DISABLE=1 tar cf - swarm/<stack>.yml | ssh root@192.168.50.250 'tar xf - -C /root/cloudy'
   ssh root@192.168.50.250 'cd /root/cloudy && set -a && . swarm/env/common.env && . swarm/env/prod.env && set +a && docker stack config --compose-file swarm/<stack>.yml >/dev/null'
   ```
3. Deploy and watch convergence:
   ```bash
   ssh root@192.168.50.250 'cd /root/cloudy && set -a && . swarm/env/common.env && . swarm/env/prod.env && set +a && docker stack deploy --with-registry-auth --compose-file swarm/<stack>.yml <stack>'
   ssh root@192.168.50.250 'docker service ls; docker service ps --no-trunc <stack>_<service>'
   ```
   All stacks inherit `update_config`/`rollback_config` from `x-swarm-update` (stop-first, parallelism 1, failure_action rollback). Changing only update policy does not restart tasks; changes to image/env/command/mounts do a rolling update and roll back automatically if the new task fails.
4. Notes:
   - `monitoring` is deployed from `swarm/prometheus-grafana.yml`, stack name `monitoring`.
   - `nodepad:latest` is locally built and must be present on the node running it (manager); transfer with `docker save nodepad:latest | ssh root@192.168.50.250 'docker load'` or publish it to a registry.
   - For new stateful data: add a placement constraint to the data node and use a named volume on CT `250`'s RBD rootfs, or a shared bind under `/mnt/data` for multi-node access.
   - Any new service-to-service host must use `tasks.<service>`; add networks as needed and test DNS before exposing it.
   - Keep `traefik-public` created by the `core` stack; don't pre-create it in bootstrap.
   - For Traefik changes, force update carefully: `docker service update --force core_traefik`; healthcheck must stay `["CMD", "/usr/local/bin/traefik", "healthcheck", "--ping"]`.

### 6.4 Smoke tests

Quick API/edge check from this Mac (use `.220` or `.250`):
```bash
for h in cloud.furyhawk.lol authentik.furyhawk.lol doc.furyhawk.lol \
         bin.furyhawk.lol board.furyhawk.lol media.furyhawk.lol forge.furyhawk.lol; do
  code=$(curl -sk -m 15 --resolve "$h:443:192.168.50.220" -o /dev/null -w "%{http_code}" "https://$h/")
  printf "%-26s %s\n" "$h" "$code"
done
```

Application checks on CT `250`:
```bash
# Nextcloud
ssh root@192.168.50.250 'c=$(docker ps -q --filter name=nextcloud_nextcloud | head -1); docker exec $c php occ status'
# All services converged
ssh root@192.168.50.250 'docker service ls --format "{{.Name}} {{.Replicas}}" | awk '\''{split($2,a,"/"); if(a[1]!=a[2]) print}'\'''
# Prometheus targets (from the Prometheus container); expect 18 targets up
ssh root@192.168.50.250 'c=$(docker ps -q --filter name=monitoring_prometheus | head -1); docker exec $c sh -c "wget -qO- http://127.0.0.1:9090/api/v1/targets" | head -c 500'
# After editing blackbox hosts/config, reload Prometheus without restarting it
ssh root@192.168.50.250 'c=$(docker ps -q --filter name=monitoring_prometheus | head -1); docker exec $c sh -c "wget -qO- --post-data=\"\" http://127.0.0.1:9090/-/reload"'
# Expected: 70 certs, file mode 0600
ssh root@192.168.50.250 'ls -l /mnt/data/traefik/acme.json'
```

To add a hostname to synthetic monitoring, edit `swarm/prometheus/prometheus.yml` (`blackbox-http` targets), copy it to `/mnt/data/prometheus/prometheus.yml`, and reload Prometheus. Keep only endpoints whose expected HTTP code is `200/301/302/401/403` in the module; add a new module in `swarm/prometheus/blackbox.yml` if stricter status handling is needed.

Also check public WAN path when needed:
```bash
curl -skI --resolve cloud.furyhawk.lol:443:101.100.160.113 https://cloud.furyhawk.lol/ | head -1
```

### 6.5 Rebooting nodes / planned downtime

**Rebooting CT `250` (manager + edge + stateful workloads) — expect public downtime:**
1. Announce a window; verify old CT `906` is still stopped and `onboot=0`.
2. Take a snapshot/backup if available; note current image digests (`docker service ls --format '{{.Name}} {{.Image}}'` or `docker service inspect`).
3. Optionally stop worker workloads? Not required; Swarm manager reboot does not stop worker tasks, but Traefik/manager-pinned stateful tasks stop.
4. From `dc00`: `pct reboot 250` (or `pct shutdown 250 --timeout 60 && pct start 250`).
5. After SSH returns, verify:
   ```bash
   ip -br addr                       # eth0 .250 and eth1 .220 up
   cat /etc/resolv.conf              # no search line
   systemctl is-active docker
   docker node ls
   docker service ls
   ```
   If `core_traefik`, `crowdsec_traefik-bouncer`, `authentik_authentik-server`, or `services_postgres_db` are still starting, wait 30-60s; Traefik errors about missing middleware/tasks during the first minute are expected until those tasks start. `services_api_server` may restart once while `tasks.postgres_db` DNS is not yet ready; confirm it reaches `1/1` and logs show migrations complete.
6. Re-run smoke tests (6.4). If a service is stuck, inspect `docker service ps <name> --no-trunc` and `docker service logs --since 5m <name>`, then `docker service update --force <name>` only if needed.

**Rebooting CT `251` (worker):**
- Drain first: `ssh root@192.168.50.250 'docker node update --availability drain cloudy-prod-02'`, wait for tasks to move (or accept service capacity loss if manager is full), reboot CT `251` via `pct reboot 251` from `dc00`, verify `docker node ls`, then `docker node update --availability active cloudy-prod-02`.

**Proxmox host `dc00` maintenance:**
- Both prod CTs live on `dc00`; a host reboot is a full production outage. Plan a maintenance window, ensure Ceph health, check whether Proxmox HA is enabled, and test live migration / failover on dev first. If CT live migration is used with Ceph RBD rootfs, verify `.220` alias, CephFS mount, and Traefik ports on the destination node before shifting traffic.

**Pi-hole / DNS maintenance:**
- Both resolvers (`.155`, `.240`) are managed by `make pihole ENV=dev` (`ansible/Playbooks/pihole.yml`). `/etc/dnsmasq.d/99-cloudy.conf` resolves `dev.furyhawk.lol` → `192.168.50.241` and the production zone `furyhawk.lol` (apex + all subdomains) → `192.168.50.250` for LAN clients. Edit the Ansible template/inventory rather than only the live file so the next run does not overwrite the change.
- The production entry is `address=` only (no `local=/furyhawk.lol/`) so MX/TXT/SRV lookups for the zone still go upstream; the dev entry keeps `local=/dev.furyhawk.lol/`.
- Pi-hole v6 requires `misc.etc_dnsmasq_d = true`; restart `pihole-FTL` after edits (the playbook does this).
- Replace OPNsense DHCP option 6 (`192.168.50.155` + `1.1.1.1`) with `.155` + `.240` when router access is available.

### 6.6 Backups and restore (currently a gap — implement first)

Current status: `pvesh get /cluster/backup` returns `[]` and `ha-manager status` shows no HA resources. Old CT `906` is the only rollback copy today.

Design target:
1. **CT `250` and `251` rootfs (includes Docker images and named volumes on CT `250` RBD):** schedule PBS or `vzdump` backups with retention. Note `mp0` has `backup=0`; `/mnt/data` is **not** included in the CT backup.
2. **CephFS `/mnt/data`:** use CephFS snapshots (e.g. `ceph fs snap-schedule` if enabled on the directory/subvolume) or an offsite `restic`/`rsync` of `/mnt/pve/cephfs/cloudy-prod` plus config files. Exclude live `acme.json` from generic rsync overwrite, or snapshot at filesystem level; treat `acme.json` as a secret backup.
3. **Config/repo:** keep `/root/cloudy/swarm` (including gitignored `env/prod.env`) and `/mnt/data/config`, `/mnt/data/traefik/acme.json`, `/mnt/data/grafana/provisioning`, `/mnt/data/prometheus/prometheus.yml`, and SSH/Proxmox config in a secure config backup.
4. **Databases:** in addition to crash-consistent volume snapshots, run logical dumps (Postgres, Nextcloud, Authentik, Docmost, etc.) periodically; verify restore.
5. **Restore runbook:** create a new LXC with `scripts/create-lxc-proxmox.sh` / Ansible inventory, restore CT rootfs + named volumes and `/mnt/data`, copy `acme.json` (0600), deploy stacks with env, verify hostnames; keep old CT `906` stopped until a restore test succeeds.

### 6.7 Troubleshooting quick reference

| Symptom | First check | Fix |
| --- | --- | --- |
| `lookup tasks.<svc> ... no such host` | Are both services on a shared overlay? Is the target service running? | Add shared network (`traefik-public` or dedicated) to the consumer; redeploy; verify with a temp container |
| Single-label connection fails / `operation not permitted` in Docker logs | Expected VIP/IPVS limitation in unprivileged LXC | Replace single-label host with `tasks.<service>`; never try to fix IPVS inside the CT |
| Service resolves to `101.100.160.113` | LXC or container has `search` domain | `pct set <vmid> --delete searchdomain`; remove `search` from `/etc/resolv.conf`; restart Docker |
| Traefik `middleware "crowdsec-bouncer@swarm" does not exist` | During first minute after boot, stacks may not be ready | Wait for `crowdsec_traefik-bouncer`/`authentik_authentik-server` 1/1; if persistent inspect their tasks/logs |
| `services_api_server` starts slowly / waiting for DB | New wait loop logs `waiting for tasks.postgres_db:5432...` until Postgres is reachable | Wait for `services_postgres_db` 1/1; `api_server` should start after the loop without crashing; healthcheck should go healthy within 60s |
| Cert renewal warnings / Namecheap errors | Traefik ACME logs; `acme.json` ownership/mode | Keep `0600`, single Traefik writer; serialize cert work; avoid loading prod dynamic config on dev |
| Disk full on CT `250` | `df -h / /mnt/data`, `docker system df` | Remove unused images/build cache; never prune volumes without backup; do not put Docker data-root on CephFS |
| `.220` unreachable | `pct config 250`, `ip -br addr` inside CT `250`, `pct status 906` | Ensure CT `250` `net1` is up and legacy CT `906` is stopped; check OPNsense DNAT/ARP |
| Need full rollback to old production | Old CT `906` stopped, old data intact | Stop CT `250`; `pct set 250 --delete net1`; `pct set 906 --onboot 1 && pct start 906` (note new writes after cutover are not on CT `906`; sync/accept loss first) |
| Forgot a stack name | `docker stack ls` | Monitoring = `swarm/prometheus-grafana.yml` deployed as `monitoring`; `core_gantry` intentionally `0/0` |

### 6.8 Decommissioning legacy CT `906` (after soak + restore test)

1. Keep a PBS/vzdump backup and/or Ceph RBD snapshot of `vm-906-disk-0`; record its config.
2. Confirm all production writes are on CT `250`/`251`; no hostnames or configs still reference `192.168.50.220` except the CT `250` alias.
3. Remove old CT `906` (or leave stopped but excluded from backups) after the retention window; update `plan/plan-proxmox-lxc.prompt.md` and SKILL with the final date.
4. Reclaim Ceph capacity; verify `ceph -s` and CT `250`/`251` disk headroom.

## 7. References

- [Production plan](plan-proxmox-lxc.prompt.md)
- [Cloudy Swarm operator skill](../.github/skills/cloudy-swarm/SKILL.md)
- [Repository README](../README.md)
- [Repository AGENTS.md](../AGENTS.md)
