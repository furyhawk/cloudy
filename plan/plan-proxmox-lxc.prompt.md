# Plan: Proxmox LXC Hosting with Traefik and Local Domain Routing

Host the repo's Docker Swarm stacks (starting from [swarm/core.yml](../swarm/core.yml)) on Proxmox LXC containers: a local-network development environment with local DNS + HTTPS, designed to scale by adding LXC nodes and to promote to production on another Proxmox node with minimal change.

## Current state (repo facts that shape the plan)

- [swarm/core.yml](../swarm/core.yml) is Swarm-native Traefik v3:
  - provider is `swarm` + `docker`, services opt in via labels and `traefik.constraint-label=traefik-public`
  - placement pinned by `node.labels.traefik-public.traefik-public-certificates == true`
  - host-mode ports (`mode: host`) for 80/443 and extra TCP entrypoints
  - ACME hardcoded: `certificatesresolvers.le.acme.caserver=https://acme-v02.api.letsencrypt.org/directory` + `tlschallenge=true`
  - cert storage is the node-local named volume `traefik-public-certificates`
  - dynamic config is bind-mounted from `/mnt/data/config/traefik/services.yml`
  - global HTTPS middleware is env-driven via `TRAEFIK_HTTPS_MIDDLEWARES` (CrowdSec or empty)
  - dashboard uses basic auth from `${USERNAME}` / `${HASHED_PASSWORD}`
- [makefile](../makefile) deploys by running `git pull` then `docker stack deploy` **from the host shell**, with `swarm/.env` sourced.
- `DOMAIN`, `EMAIL`, `LOCALDOMAIN`, `USERNAME`, `HASHED_PASSWORD` are **not** in `swarm/.env`; they come from [config/profile.d/99profile.sh](../config/profile.d/99profile.sh) (`DOMAIN=furyhawk.lol`, `LOCALDOMAIN=$(hostname).local`). Any non-interactive deploy/CI breaks unless the profile is loaded.
- App stacks hardcode the current host IP `192.168.50.220` (Postgres host, `NEXTCLOUD_TRUSTED_PROXIES`, Prometheus Traefik target) — not portable to new nodes.
- `LOCALDOMAIN` is a `.local` (mDNS) name; `.local` is reserved for mDNS and is poor for a routed dev domain.
- [swarm/adguardhome.yml](../swarm/adguardhome.yml) runs DNS inside Swarm and expects a Traefik `dns` entrypoint that is commented out in core.yml. DNS must not depend on the Docker/Swarm edge it serves.
- A Pi-hole already exists on the LAN at `192.168.50.155` (Traefik file route `pihole.furyhawk.lol` in [swarm/traefik/services.yml](../swarm/traefik/services.yml)); it is the natural place for local wildcard DNS.
- Proxmox cluster `norfolk` (quorate): `dc00` `192.168.50.210`, `dc09` `192.168.50.209`, `dc10` `192.168.50.211`; root SSH to `dc10` via `root@dc10.lan`; LAN `192.168.50.0/24`; OPNsense firewall/router (DHCP can stay here). The current `cloudy.local` `192.168.50.220` host is LXC `906` (`swarm`) on `dc10`, rootfs `ceph_pool`.
- [scripts/create-k8s-proxmox.sh](../scripts/create-k8s-proxmox.sh) is the existing precedent for Proxmox provisioning over SSH.
- Ansible inventory/playbooks exist under [ansible/](../ansible).

## Target architecture

```
LAN clients / dev laptops
   │  DNS: *.dev.furyhawk.lol -> 192.168.50.241   (DHCP or manual)
   ▼
┌──────────────────────────── Proxmox node (e.g. proxmox00) ───────────────────────────┐
│                                                                                      │
│  Pi-hole LXC (unprivileged, no Docker)        LXC cloudy-dev-01 (unprivileged)      │
│  existing .155 or new .240                     ┌──────────────────────────────────┐  │
│  ┌──────────────────────────────┐              │ Docker CE + Swarm (1 manager)    │  │
│  │ Pi-hole (dnsmasq)            │              │  Traefik  :80/:443 (host mode)   │  │
│  │ address=/dev.furyhawk.lol/   │              │  core stack                      │  │
│  │   192.168.50.241             │              │  apps / services / data stacks   │  │
│  │ forward other zones upstream │              │  /mnt/data  (mp0 from Proxmox)   │  │
│  └──────────────────────────────┘              └──────────────────────────────────┘  │
│                                                              │                        │
└──────────────────────────────────────────────────────────────┼────────────────────────┘
                                                               │ Swarm overlay (optional)
┌──────────────────────────── Proxmox node (e.g. proxmox01) ────┼────────────────────────┐
│  LXC cloudy-prod-01 (manager + edge)   LXC cloudy-prod-02..N (workers)                 │
│  separate Swarm per environment; same stack files, prod env file, prod DNS/TLS/secrets  │
└────────────────────────────────────────────────────────────────────────────────────────┘
```

Scale-out is horizontal: add an unprivileged LXC on another Proxmox node, run the same bootstrap, join it to the environment Swarm, and let Swarm schedule replicas. All stack definitions stay identical; only env files / inventory differ between dev and prod.

## Decisions

| Area | Decision | Rationale |
| --- | --- | --- |
| Orchestrator | Keep **Docker Swarm** (existing stack format) | core.yml and all stacks are Swarm-native; no migration to k8s needed for this goal. |
| LXC type | **Unprivileged** Debian 12/13 LXC, `features: nesting=1,keyctl=1` | Docker/Swarm inside LXC needs nesting and keyctl; unprivileged avoids privileged-container risk. |
| Dev layout | On `dc10`: `pihole` LXC 240 as secondary resolver (primary stays the existing `.155` Pi-hole at `pi.local`) + `cloudy-dev-01` LXC 241 (single-node Swarm manager + edge + apps) | Small footprint for local dev while preserving the multi-node design. DNS stays independent of Docker/Swarm, and two matching resolvers cover DHCP failover. |
| Prod layout | Dedicated Swarm on proxmox01: `cloudy-prod-01` (manager + edge) + worker LXC(s); optionally 3 managers for quorum | Separate blast radius, security posture and upgrade cadence; same repo/stacks promoted via env. |
| Local domain | Owned domain subdomain: `dev.furyhawk.lol` (dev), `furyhawk.lol` (prod). No `.local` | Allows public-CA issuance via DNS-01 and matches prod naming; `.local` is mDNS and has TLS/interop issues. One `DOMAIN` per environment. |
| DNS | **Pi-hole** (existing `192.168.50.155` or dedicated LXC) with dnsmasq wildcard `address=/dev.furyhawk.lol/<edge IP>`; OPNsense/Unbound or Technitium only as secondary/fallback | Pi-hole is already on the LAN at `.155`; one dnsmasq line covers apex + all subdomains, so zero DNS change per new service. Not inside Swarm. |
| TLS dev | Let's Encrypt **DNS-01** via DNS provider token (recommended when internet + API token available); fallback: local step-ca ACME | DNS-01 works even though dev A records point at private IPs. LE HTTP-01/TLS-ALPN cannot validate private-only names. |
| TLS prod | LE DNS-01 (per-host by default, wildcard optional) or HTTP-01/TLS-ALPN for public names; same resolver name `le` | Existing router labels need no change; DNS-01 also covers internal-only names. |
| Cert storage | Bind mount `/mnt/data/traefik/acme.json` (0600) instead of named volume | Survives LXC rebuild, backed up with data; single writer per cluster. |
| Storage | **Ceph in Proxmox**: LXC rootfs on Ceph RBD (`ceph_pool` storage, HA-capable); `/mnt/data` via Proxmox `mp0` bind mount from CephFS (`/mnt/pve/cephfs/cloudy-<env>`, `backup=0`); `/var/lib/docker` stays on the CT rootfs (RBD block device), not on CephFS | RBD rootfs gives snapshots, live migration and Proxmox HA; CephFS shares `/mnt/data` across nodes; overlay2/data-root must not use CephFS/NFS as its backing store. |
| Config | Per-environment env files (`swarm/env/*.env`, gitignored values + `.example`), explicit vars, no shell-profile dependency | Same behavior from workstation, CI and LXC; secrets can be SOPS-encrypted or injected by CI. |
| Deploy | Docker context over SSH (or CI job) + `stack deploy`; no `git pull` on target; pin images and add rolling update config | Reproducible deploys; target nodes stay cattle. |
| IaC | OpenTofu (`bpg/proxmox`) for LXC provisioning + Ansible for container bootstrap/config + Makefile for stacks; script fallback `scripts/create-lxc-proxmox.sh` if Tofu is too heavy | Declarative, repeatable across Proxmox nodes and environments. |
| Secrets | SOPS/age for env files; Docker secrets for prod credentials; never in git | Current `.env` has weak defaults; rotate them during migration. |

## LXC layout (illustrative IPs/VMIDs; pick free ones)

| VMID | Proxmox | Name | Role | vCPU / RAM / Disk | IP | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| 240 | dc10 | `pihole` | Secondary DNS resolver (primary stays the existing `.155` Pi-hole) | 1 / 1024M / 8G | 192.168.50.240 | Provisioned: no Docker, Pi-hole v6 (Core v6.7 / FTL v6.9.1), same upstreams (`8.8.8.8`, `8.8.4.4`) and same dev wildcard as `.155`. Gives DHCP failover a matching second resolver |
| 241 | dc10 | `cloudy-dev-01` | Swarm single manager, Traefik edge, all dev stacks | 4 / 12G / 64G | 192.168.50.241 | Provisioned + bootstrapped (Swarm leader, labels, `traefik-public` network, `mp0` `/mnt/data` CephFS) |
| 250 | proxmox01 | `cloudy-prod-01` | Prod Swarm manager + edge | 4 / 8G / 64G | 192.168.50.250 | `mp0` shared `/mnt/data` (CephFS) |
| 251 | proxmox01 | `cloudy-prod-02` | Prod Swarm worker | 4 / 8G / 64G | 192.168.50.251 | Optional scale-out, same CephFS mount |
| (optional) | proxmox00/01 | `cloudy-prod-03` | Prod third manager (quorum) | 2 / 4G / 32G | 192.168.50.252 | Only for HA quorum |

### LXC config (template applied by IaC / `pct`)

```yaml
arch: amd64
cores: 4
memory: 12288
swap: 0
unprivileged: 1
features: nesting=1,keyctl=1
onboot: 1
ostype: debian
rootfs: ceph_pool:vm-241-disk-0,size=64G
mp0: /mnt/pve/cephfs/cloudy-dev,mp=/mnt/data,backup=0
net0: name=eth0,bridge=vmbr0,ip=192.168.50.241/24,gw=192.168.50.1,type=veth
nameserver: 192.168.50.240
searchdomain: dev.furyhawk.lol
```

Notes:

- Storage IDs: the cluster's RBD storage is `ceph_pool` (pool `ceph_pool`, content `images,rootdir`); CephFS filesystem `cephfs` (`cephfs_data`/`cephfs_metadata`) is registered as Proxmox storage `cephfs` (`pvesm add cephfs cephfs --content backup,snippets,vztmpl,iso --fs-name cephfs`) and mounts at `/mnt/pve/cephfs`; `/mnt/pve/cephfs/cloudy-dev` is created and owned `100000:100000`.
- Keep `/var/lib/docker` on the CT rootfs (Ceph RBD block device; overlay2 is fine on RBD). Do not point Docker `data-root` at the CephFS `/mnt/data` mount (overlay2 over CephFS/NFS is unsupported/slow).
- `nesting=1` enables Docker; `keyctl=1` is required for Docker 20.10+/Swarm keyrings in unprivileged LXC.
- Only if Docker/Swarm logs permission/AppArmor errors, add the minimum fallback (`lxc.cgroup2.devices.allow: a`, or `lxc.apparmor.profile: unconfined`) and record why. Do not make LXCs privileged.
- `swap: 0` keeps memory behavior bounded; size `memory` to cover OS + service limits.
- **Unprivileged UID mapping**: root in CT = host 100000, `PUID=1000` in CT = host 101000. On the CephFS host path, `chown 100000:100000 /mnt/pve/cephfs/cloudy-<env>` and `chown -R 101000:101000` app-owned subdirs (or configure `lxc.idmap`); otherwise containers see ownership mismatches. Keep `PUID=1000` / `PGID=1000` in env.
- `mp0 ... backup=0`: exclude bulk data from Proxmox CT backups; back it up with CephFS snapshots (`ceph fs snapshot`/`.snap`) and PBS/rsync instead.
- `onboot: 1`; with rootfs on Ceph RBD the LXC is HA-capable — add manager/edge CTs to a Proxmox HA group (`ha-manager add ct:<vmid>`) and leave workers non-HA to preserve failover capacity.

### Proxmox host preparation (per Proxmox node)

- Kernel modules on boot (`/etc/modules-load.d/cloudy.conf`): `overlay`, `br_netfilter`, `vxlan` (needed for multi-node Swarm overlay), `nf_conntrack`.
- Sysctl (`/etc/sysctl.d/99-cloudy.conf`): `net.ipv4.ip_forward=1`, `net.bridge.bridge-nf-call-iptables=1`, `fs.inotify.max_user_instances=1024`, `fs.inotify.max_user_watches=524288` (shared kernel; many containers exhaust inotify).
- Proxmox firewall: default deny inbound; allow SSH from admin subnet; allow 80/443 from LAN to the edge LXC only; allow Swarm ports between Swarm LXC IPs (TCP 2377, TCP/UDP 7946, UDP 4789); allow DNS 53 TCP/UDP from LAN to the Pi-hole IP (`.155` if reusing the existing Pi-hole, otherwise the new LXC).
- Proxmox Backup Server schedule for LXC rootfs (RBD); CephFS snapshots (or rsync/PBS) for `/mnt/data`; keep a pre-upgrade `pct snapshot`.
- Ceph prerequisites (Ceph is already used in Proxmox): `ceph -s` HEALTH_OK (currently HEALTH_WARN: insecure key types, older daemons); `ceph_pool` RBD storage active on every node in `pvesm status`; `cephfs` storage active and mounted at `/mnt/pve/cephfs` (only 1 MDS on `dc10` today — add a standby on another node for HA); CRUSH failure domain is `host` but `ceph_pool` is size 2/min_size 2, which loses writability when one replica is gone — use size 3/min_size 2 before relying on Proxmox HA; 3 MONs (dc00, dc09, dc10) are already in quorum.

## Provisioning and bootstrap (IaC)

1. **Provision LXCs** with OpenTofu + `bpg/proxmox` under `infra/proxmox/` (per-env tfvars, remote state outside repo). If avoiding OpenTofu, add `scripts/create-lxc-proxmox.sh` modeled on `create-k8s-proxmox.sh` (uses `pct` over SSH from the Proxmox host) with the same inputs.
2. **Ansible bootstrap** (`ansible/Playbooks/proxmox-lxc.yml` + `ansible/inventory/{dev,prod}.yml`):
   - base packages, timezone, `deploy` SSH user + sudo, key-only SSH, hostname/Search domain
   - install Docker CE, write `/etc/docker/daemon.json` (bounded log driver, metrics), add deploy user to `docker` group
   - `docker swarm init --advertise-addr <node-ip>` on the manager; join token saved/secret-managed; workers run `docker swarm join`
   - label nodes: `docker node update --label-add traefik-public.traefik-public-certificates=true` for the edge, plus `data=true` and any per-volume placement labels on the stateful node
   - create overlay network `traefik-public` (`--attachable`, idempotent check before create)
   - create `/mnt/data` layout on the CephFS `mp0` (host path `/mnt/pve/cephfs/cloudy-<env>` already exists and is chowned for the unprivileged idmap) and copy Traefik dynamic config / acme file with correct owner/mode
3. **Inventory**: `ansible/inventory/dev.yml`, `ansible/inventory/prod.yml` with `ansible_host`, `swarm_role`, `swarm_labels`.
4. **Make targets**: `infra-plan`, `infra-apply ENV=dev`, `bootstrap ENV=dev`, `deploy-core ENV=dev`, `deploy-* ENV=dev`.

## DNS design

- **Pi-hole** (reuse the existing Pi-hole at `192.168.50.155` if it is standalone; otherwise run it in a dedicated `pihole` LXC; never inside Swarm/edge):
  - Pi-hole is dnsmasq underneath. Add a wildcard for the dev zone in a dnsmasq drop-in: `/etc/dnsmasq.d/99-cloudy.conf`. Pi-hole v6 ignores `/etc/dnsmasq.d` by default and only loads it when `misc.etc_dnsmasq_d = true` in `/etc/pihole/pihole.toml` (`pihole-FTL --config misc.etc_dnsmasq_d true`), then restart `pihole-FTL`; alternatively put the line in `misc.dnsmasq_lines`. `/etc/pihole/dnsmasq.d` is not read by Pi-hole v6.
    ```conf
    address=/dev.furyhawk.lol/192.168.50.241
    ```
  - `address=/dev.furyhawk.lol/<edge IP>` answers the apex and every subdomain with that A record and never forwards the zone upstream. Add `local=/dev.furyhawk.lol/` if you want strict local-zone behavior, and verify AAAA returns NODATA (no upstream leak).
  - The Local DNS Records UI does not reliably express wildcards; use the dnsmasq line and manage it via Ansible.
  - Upstreams: Pi-hole forwards non-local queries to OPNsense or external resolvers; make sure OPNsense does not forward back to Pi-hole (loop). If OPNsense currently hands itself out as DNS, change DHCP option 6 for the dev LAN scope to the Pi-hole IP (or Pi-hole primary + OPNsense secondary).
  - DHCP: either keep OPNsense DHCP (recommended; only change handed-out DNS) or enable Pi-hole DHCP after disabling OPNsense DHCP to avoid two DHCP servers. Configure Pi-hole conditional forwarding only if router-local hostnames are needed.
  - Pi-hole filtering can break app telemetry/API domains; allowlist `dev.furyhawk.lol` and any required service domains when diagnosing. The Pi-hole Web UI is already routed at `pihole.furyhawk.lol` via [swarm/traefik/services.yml](../swarm/traefik/services.yml); protect it with admin auth/Authentik.
  - Firewall/listen: allow 53 TCP/UDP from the LAN/VLAN only; avoid "Permit all origins" unless a Docker network truly needs it; never expose Pi-hole to WAN.
- Secondary resolver: provisioned as a second Pi-hole v6 in LXC `240` (`192.168.50.240`, inventory host `pihole2`) — identical wildcard (`address=/dev.furyhawk.lol/192.168.50.241` + `local=/dev.furyhawk.lol/`) and upstreams (`8.8.8.8`, `8.8.4.4`), managed by `ansible/Playbooks/pihole.yml`. Both resolvers must carry the identical wildcard or clients with failover will intermittently fail local names.
  - DHCP option 6 (OPNsense, `192.168.50.1`) currently hands out `192.168.50.155` and `1.1.1.1`. The public `1.1.1.1` has no wildcard and answers `dev.furyhawk.lol` with the public `101.100.160.113`, so set OPNsense `Services > DHCPv4 > [LAN] > DNS servers` to `192.168.50.155` and `192.168.50.240` (drop `1.1.1.1`) and renew leases. There is no OPNsense API/SSH access from this repo/automation yet — this one change is manual.
  - OPNsense Unbound (`local-zone`/`local-data` with the same wildcard) remains an alternative secondary if no second Pi-hole is wanted.
- Never run the primary resolver inside the Swarm/edge LXC; if the existing `.155` Pi-hole lives on the old `cloudy.local` host being decommissioned, migrate it to its own LXC first.
- Flat hostnames only (`app.dev.furyhawk.lol`); a single wildcard label does not cover `a.b.dev.furyhawk.lol`.
- Retire `.local` for service hostnames (`LOCALDOMAIN=$(hostname).local` in `99profile.sh`). For dev, set `DOMAIN=dev.furyhawk.lol`; either map `LOCALDOMAIN` to the same value or remove the dual `DOMAIN`/`LOCALDOMAIN` router labels during cleanup (duplicate rules with different auth middleware are a security footgun — e.g. dozzle has `authentik-fwd` on DOMAIN and `admin-auth` on LOCALDOMAIN).

## TLS design

Keep router label `tls.certresolver=le` in all environments; change only resolver static config via env:

### Dev — Option A (recommended when Namecheap API access works): LE DNS-01 via Namecheap

- Requires Namecheap API credentials (`NAMECHEAP_API_USER`, `NAMECHEAP_API_KEY`) in the env file / Swarm secret; optional `NAMECHEAP_SANDBOX=false`.
- Traefik flags:
  - `--certificatesresolvers.le.acme.caserver=https://acme-v02.api.letsencrypt.org/directory`
  - `--certificatesresolvers.le.acme.dnschallenge=true`
  - `--certificatesresolvers.le.acme.dnschallenge.provider=namecheap`
- Traefik issues **per-host certificates on demand** for each router `Host(...)` rule using DNS-01 TXT records; no public A record or inbound challenge is needed, and existing router labels stay unchanged.
- Works with private A records; browsers trust it without installing a CA.
- Avoid `tls: true` self-signed routers from the legacy local files.

Namecheap DNS-01 constraints (important):

- **API access is gated**: enable API access in Namecheap (`Profile > Tools > API Access`), satisfy Namecheap's eligibility rules (account balance/spend or domain count), and **whitelist the egress IPv4** used by the Proxmox/Docker host. Namecheap only accepts IPv4 whitelist entries; the provider auto-detects the public egress IP, so a dynamic home IP will break issuance until the whitelist is updated.
- **BasicDNS only**: the domain must use Namecheap BasicDNS (custom nameservers/third-party DNS are not manageable through the API).
- **Whole-zone rewrites**: `namecheap.domains.dns.setHosts` replaces the complete host list, and lego has no mutex around it. Concurrent per-host certificate issuance can race and clobber `_acme-challenge` TXT records. Serialize stack deployments while certs are being issued, or pre-issue a **wildcard** cert (`*.dev.furyhawk.lol`); in Traefik v3.8 wildcard generation is configured through a dynamic TLS store (`tls.stores.default.defaultGeneratedCert` with `resolver: le` + wildcard domain), not a static `acme.domains` flag.
- **Rate limits**: Namecheap allows roughly 50 calls/min, 700/hour, 8000/day; each challenge takes several get/set calls.
- Prefer a dedicated Namecheap account/API user with minimal exposure because the API key is account-wide and can edit DNS for all domains in the account.

### Dev — Option B (offline / no DNS API access): local CA

- Run step-ca in a small LXC (or alongside Pi-hole in a dedicated CA LXC, not in the edge) and point Traefik at its ACME directory:
  - `--certificatesresolvers.le.acme.caserver=https://step-ca.lan:9000/acme/acme/directory`
  - `--certificatesresolvers.le.acme.httpchallenge=true` (or `tlschallenge=true`; step-ca does not support ACME DNS-01)
  - mount step-ca root CA into Traefik and set `SSL_CERT_FILE=/certs/root_ca.crt` (Go trust store), and
  - distribute the CA root to dev machines (Ansible/MDM/keychain/trust store).
- Per-host on-demand certs are issued for router `Host(...)` rules.

Rules of thumb:

- LE HTTP-01/TLS-ALPN-01 require the validation server to reach the name over the public internet — impossible for private-only dev names. Use DNS-01 or a local CA.
- Make `core.yml` challenge flags env-selectable while preserving the current default (`tlschallenge=true`) for the existing host.
- Store acme state at `/mnt/data/traefik/acme.json` (`0600`). One Traefik writer per cluster. For multi-edge prod, keep a single edge or pre-issue a wildcard cert (step-ca/cron) and serve it via file provider (`tls.stores.default.defaultCertificate`) — don't race ACME across nodes on shared storage.
- Prod public names can use the same Namecheap DNS-01 flow; a wildcard cert (`*.furyhawk.lol`) is preferable for Namecheap to minimize API calls and avoid concurrent whole-zone rewrites.
- If Namecheap API access or IP whitelisting is a blocker for the local dev environment, prefer Option B (step-ca) for dev and reserve Namecheap DNS-01 for prod.

## `swarm/core.yml` changes (surgical)

1. **Pin image**: replace `traefik:latest` with a pinned `traefik:v3.x` (digest for prod); update via Renovate/PRs.
2. **Env-drive ACME** while preserving current behavior:
   ```yaml
   - --certificatesresolvers.le.acme.email=${EMAIL?Variable not set}
   - --certificatesresolvers.le.acme.caserver=${ACME_CASERVER:-https://acme-v02.api.letsencrypt.org/directory}
   - --certificatesresolvers.le.acme.storage=/certificates/acme.json
   - --certificatesresolvers.le.acme.tlschallenge=${ACME_TLSCHALLENGE:-true}
   - --certificatesresolvers.le.acme.dnschallenge=${ACME_DNSCHALLENGE:-false}
   - --certificatesresolvers.le.acme.dnschallenge.provider=${ACME_DNS_PROVIDER:-namecheap}
   ```
   Implemented without `acme.domains`: Traefik issues per-host certificates on demand for router `Host(...)` rules using DNS-01. In Traefik v3.8 a wildcard cert uses the dynamic TLS store `defaultGeneratedCert` (with `resolver: le` + wildcard domain), not a static `acme.domains` flag.
   `NAMECHEAP_API_USER`, `NAMECHEAP_API_KEY`, and `NAMECHEAP_SANDBOX` are passed to Traefik environment (source the key from a Swarm secret in prod).
3. **Cert persistence**: replace `traefik-public-certificates:/certificates` with `/mnt/data/traefik/acme.json:/certificates/acme.json` (file mounted rw, `0600`, owned by root inside CT). Keep the named volume path unused/removable.
4. **Health + rollout**:
   - add `--ping=true` and healthcheck `test: ["CMD", "/usr/local/bin/traefik", "healthcheck", "--ping"]` (the binary moved from `/traefik` to `/usr/local/bin/traefik`; `/traefik` fails the healthcheck with `stat /traefik: no such file or directory` and Swarm rolls the update back)
   - `deploy.restart_policy: { condition: any }`
   - `deploy.update_config: { parallelism: 1, delay: 10s, order: stop-first, failure_action: rollback }` (stop-first because host-mode ports and single replica)
   - `deploy.resources.limits` to bound Traefik within the LXC.
5. **Middleware/auth**: keep `TRAEFIK_HTTPS_MIDDLEWARES` (dev empty; prod `crowdsec-bouncer@swarm`). Put `USERNAME` and `HASHED_PASSWORD` in the env file using single quotes so `$apr1$...` is not shell-expanded. For prod prefer Authentik forward-auth over basic auth.
6. **Providers**: keep Swarm provider; on a pure-Swarm deployment drop the unused `--providers.docker*` flags (or leave for minimal diff). Keep `exposedbydefault=false` and the constraint label.
7. **Host-mode ports**: keep host mode for real client IPs. Optionally trim unused entrypoints in dev (mail/MQTT/etc.) with an env-driven/minimal local stack; otherwise keep core.yml unchanged and restrict at the Proxmox firewall.
8. **Dynamic config**: mount `/mnt/data/config/traefik/services.yml`; manage it via Ansible (`traefik_dynamic_config_file`). The dev edge uses `swarm/traefik/dev_services.yml` (empty) instead of `services.yml`: every file router with `certResolver: le` triggers a Namecheap DNS-01 challenge at Traefik startup, and firing ~20 prod hostnames at once hit `Too many requests` / whole-zone `setHosts` races (lego `405`). Keep prod routers on the prod edge only, or pre-issue a wildcard cert.

## Portability cleanup in other stacks

- Replace hardcoded `192.168.50.220`:
  - `swarm/services.yml`: `DATABASE__HOSTNAME` -> `${DATABASE__HOSTNAME}`
  - `swarm/authentik.yml`: `AUTHENTIK_POSTGRESQL__HOST` -> env var
  - `swarm/docmost.yml`: DB URL host -> env var
  - `swarm/prometheus/prometheus.yml`: Traefik target -> `tasks.core_traefik:8082` (overlay) or `${TRAEFIK_METRICS_TARGET}`
- `NEXTCLOUD_TRUSTED_PROXIES` -> `${TRUSTED_PROXIES}` from env (new edge IP / subnet).
- Stateful data:
  - Swarm named volumes are node-local; they do not replicate. For dev single node they work, but backups/restore must include them, or convert long-lived data (e.g. WeKan/FerretDB, Nextcloud) to bind mounts under `/mnt/data/...` for portability.
  - Prefer running Postgres/Redis in a dedicated data LXC (or `data` stack pinned to `node.labels.data == true` with `/mnt/data` shared mount), and have apps reach it via overlay service DNS (`postgres:5432`) instead of a host IP when feasible.
  - Never scale a stateful service with a local volume beyond one replica.

## Environments, deploy and secrets

- Env layout:
  - `swarm/env/common.env.example` (shared, non-secret defaults)
  - `swarm/env/dev.env.example` + `swarm/env/dev.env` (gitignored)
  - `swarm/env/prod.env.example` + `swarm/env/prod.env` (gitignored; SOPS-encrypted variant optional)
  - Must include explicit: `DOMAIN`, `LOCALDOMAIN` (until retired), `EMAIL`, `USERNAME`, `HASHED_PASSWORD`, `ACME_CASERVER`, `ACME_TLSCHALLENGE`, `ACME_DNSCHALLENGE`, `ACME_DNS_PROVIDER`, `NAMECHEAP_API_USER`, `NAMECHEAP_API_KEY`, `NAMECHEAP_SANDBOX` (if DNS-01), `TRAEFIK_HTTPS_MIDDLEWARES`, DB host/user/password, `PUID`/`PGID`, `TZ`, storage paths.
  - `swarm/.env` remains as-is for the existing host until migration completes; new vars live in `swarm/env/*.env.example`.
- Makefile:
  - `ENV ?= dev`; source `swarm/env/$(ENV).env`
  - `DOCKER_CONTEXT ?= cloudy-$(ENV)`; use `docker --context $(DOCKER_CONTEXT) stack deploy ...` (create context once: `docker context create cloudy-dev --docker "host=ssh://deploy@192.168.50.241"`)
  - remove `pull` prerequisite from deploy targets (or make it opt-in); stack files come from the checked-out commit / CI workspace
  - add provisioning targets (`infra-apply`, `bootstrap`, `deploy-core`, `deploy-all`, `remove ENV=...`)
- Config sync: Ansible copies Traefik dynamic config and `setup-*` files into `/mnt/data` over `mp0`; retire per-host `setup-*` make targets after Ansible takes over.
- Secrets:
  - SOPS+age (or Ansible Vault) for env files; CI secret store for provider tokens.
  - Prod: move critical credentials to Docker secrets (`docker secret create` from CI); reference in stacks. At minimum keep env files `0600` and out of git.
  - Rotate weak defaults currently in `.env.example` (`123456`, `change-me`, etc.) when creating new envs.
- CI (optional but recommended): Forgejo/GitHub Action builds immutable image tags/digests, deploys dev automatically on main, waits for approval then `make deploy ENV=prod`. Never build on the LXC.

## Scaling out and production rollout

### Add a node (same environment Swarm)

1. Provision an unprivileged LXC on another Proxmox node (a Ceph node with `ceph_pool` and CephFS mounted), same VLAN/L2, static IP, `nesting=1,keyctl=1`, rootfs on `ceph_pool`, `mp0` the same CephFS path `/mnt/pve/cephfs/cloudy-<env>` (if stateful/workload needs it).
2. Ansible bootstrap installs Docker + joins Swarm using the join token (secret-managed) and applies node labels.
3. Allow Swarm traffic between LXC IPs on the Proxmox firewall: TCP 2377, TCP/UDP 7946, UDP 4789; ensure host has `vxlan`/`br_netfilter`/`ip_forward`.
4. Stateless stacks scale automatically (`deploy.replicas > 1`, `update_config` start-first/rollback); Traefik discovers new tasks through the Swarm provider.

Placement labels: `traefik-public.traefik-public-certificates=true` for Traefik, `data=true` plus volume-specific labels for stateful workloads; use `deploy.placement.constraints` accordingly. Unused labels/constraints were removed after migration.

### Production on another Proxmox LXC node

- Recommended: separate Swarm per environment (`cloudy-prod-*` on proxmox01) with its own `prod` env file, domain (`furyhawk.lol`), secrets and DNS/TLS. Avoid joining prod to the dev swarm: shared control plane means dev failures/secrets touch prod, and internet-facing services change the security posture.
- Same IaC/Ansible/stacks; only inventory + env file change. Images built once in dev, promoted by immutable tag/digest; rollback = previous digest.
- Public exposure checklist (if prod is internet-facing):
  - Proxmox firewall default-deny; DNAT/forward only 80/443 (and intentional app TCP ports) to the prod edge LXC
  - public DNS wildcard `*.furyhawk.lol` -> public IP (or DDNS); keep internal-only names on split-horizon DNS with DNS-01 cert
  - enable CrowdSec (`TRAEFIK_HTTPS_MIDDLEWARES=crowdsec-bouncer@swarm`); adjust `swarm/crowdsec/whitelists.yaml` — the current RFC1918 whitelist is fine for LAN dev but would whitelist all LAN clients; for public prod whitelist only loopback/proxies
  - enable Authentik forward auth on dashboards/admin apps; don't expose Traefik dashboard with basic auth only; `api.insecure` off
  - restrict Docker socket exposure (socket-proxy for Traefik provider in prod if desired; never mount the socket into public app containers)
  - HSTS/security headers middleware chain; TLS minimum 1.2/1.3
  - PBS backups + offsite copy of `/mnt/data`; tested restore; Prometheus/Grafana/CrowdSec monitoring and alerts; cert-expiry alert
- HA notes:
  - Swarm Raft: one manager is fine for dev; for HA use 3 managers (odd quorum). Two managers tolerate zero failures.
  - Single Traefik edge is a SPOF; local dev acceptable. For prod put the edge/manager CT rootfs on Ceph RBD and enable Proxmox HA (`ha-manager add ct:250`) or run a second edge + L4/VIP; keep ACME state single-writer or switch to pre-issued wildcard cert via file provider.
  - HA depends on Ceph, not just the LXC: RBD must be replicated across ≥2 (prefer 3) Proxmox hosts and MON quorum needs 3 monitors or a tiebreaker. A single-node Ceph (all OSDs/MONs on one Proxmox host) survives restarts but not node loss. CephFS is shared — keep `acme.json` single-writer and avoid concurrent writes to the same files from multiple edges.

### Promotion workflow dev → prod

1. Merge to main, CI builds image(s) with immutable tag/digest.
2. Deploy to dev, verify.
3. Promote the same tag/digest in prod env (`make deploy ENV=prod`) after approval.
4. Config differences limited to `swarm/env/prod.env` (domain, TLS, tokens, DB host, replicas/limits, middleware).

## Migration from current host (`cloudy.local` 192.168.50.220)

- Build the new dev LXC alongside the old host (new IP `192.168.50.241`), no downtime during construction.
- Inventory current host: `/mnt/data` paths, named volumes, `.env` secrets, Traefik `acme.json`, dynamic files; export named volumes (`docker run ... tar`) or `rsync -aHAX --numeric-ids` into CephFS (`/mnt/pve/cephfs/cloudy-dev`), `chown` to the unprivileged CT ids (100000/101000); keep a backup before cutover.
- If `192.168.50.220` is already an LXC: back it up (`vzdump`/PBS), restore and adjust config to the target pattern (nesting/keyctl, `mp0`, labels), or rebuild fresh and restore data — preferred is rebuild from IaC + restore data to validate reproducibility.
- Cut DNS wildcard `*.dev.furyhawk.lol` to the new edge; verify; then decommission old host.
- Fix in-flight references: `DATABASE__HOSTNAME`, `NEXTCLOUD_TRUSTED_PROXIES`, Prometheus target, `LOCALDOMAIN` routers, adguardhome stack (move DNS out of Swarm).
- Rollback: DNS wildcard back to old IP; old host untouched until dev validation completes.

## Implementation phases

1. **Foundation**: Proxmox host prep (modules/sysctl/firewall/backups), OpenTofu (or script) creating `pihole` (unless reusing `.155`) + `cloudy-dev-01`, Ansible base/Docker/Swarm bootstrap, labels, `traefik-public` network.
2. **DNS**: add the Pi-hole dnsmasq wildcard `address=/dev.furyhawk.lol/192.168.50.241`, wire DHCP option 6 to Pi-hole (OPNsense DHCP stays if preferred), verify from a LAN client, and mirror the wildcard on a secondary resolver. Done: wildcard on `.155` (`pi.local`) and on the new secondary `.240` (`pihole2`, LXC 240, Pi-hole v6) via `make pihole ENV=dev`, both with `misc.etc_dnsmasq_d = true` and `/etc/dnsmasq.d/99-cloudy.conf`; verified apex, subdomain and deep names → `.241`, AAAA NODATA, upstream forwarding intact from both. Remaining: OPNsense DHCP option 6 lists `.155` + `1.1.1.1` — replace `1.1.1.1` with `.240` in the OPNsense UI (no API/SSH access available) and renew client leases.
3. **TLS**: obtain DNS provider API token (or deploy step-ca), choose challenge, prepare `/mnt/data/traefik/acme.json` (`0600`).
4. **Parameterize stack**: env files, `core.yml` ACME/image/health/update/acme-mount changes, makefile contexts/ENV, remove profile dependency.
5. **Deploy dev**: deploy `core`, then existing stacks; fix hardcoded IPs; migrate data; validate end-to-end. Done so far: `core` deployed on `cloudy-dev-01` — `core_traefik` 1/1 healthy, LE DNS-01 cert for `dashboard.dev.furyhawk.lol` in `/mnt/data/traefik/acme.json` (pruned to the dev cert only), `https://dashboard.dev.furyhawk.lol` → 401 basic auth, `http://` → 301. Required freeing port 25 (Debian LXC template runs Postfix; now disabled in bootstrap), removing the bootstrap-created `traefik-public` network (the core stack creates it), and fixing the healthcheck path.
6. **Production**: create `cloudy-prod-01` (+ worker) on `dc00` with the same IaC; prod env; public DNS/TLS; firewall/CrowdSec/Authentik/backups/monitoring; rehearse promotion + rollback. **Done:** `cloudy-prod-01` (LXC 250, `192.168.50.250`, manager/data, rootfs 256G) and `cloudy-prod-02` (LXC 251, `192.168.50.251`, worker) on `dc00`; `/mnt/data` on CephFS `/mnt/pve/cephfs/cloudy-prod`, shared CIFS `/mnt/media`; 2-node Swarm; `/mnt/data` and all 21 shared named volumes migrated; all 18 prod stacks deployed (`monitoring` from `prometheus-grafana.yml`, `nodepad:latest` loaded locally); OPNsense DNAT left unchanged by adding `192.168.50.220` as `net1`/`eth1` on CT 250 after stopping old LXC 906 (`onboot=0`). All 53 hostnames verified through `.220` and WAN IP `101.100.160.113`; Nextcloud, Authentik, Prometheus, api_server data paths verified. Legacy CT 906 stopped for rollback (old data intact).
7. **Scale + ops**: add worker join runbook, HA options, monitoring/alerts, restore test, docs (`README.md`, `AGENTS.md`), retire legacy host/profile vars and `adguardhome.yml`/`local_*` Traefik files.

### Production migration outcome (cutover)

- **Why `.220` alias:** OPNsense DNAT rules all target `192.168.50.220` and there is no OPNsense API/SSH automation here. After final sync, old CT 906 was shut down, CT 250 gained `net1 name=eth1,bridge=vmbr0,ip=192.168.50.220/24,type=veth`, and was restarted. Existing DNAT continues to route to the new edge without firewall edits.
- **LXC search domain removal:** `pct set <vmid> --delete searchdomain` and removing `search` from `/etc/resolv.conf` is required; with `*.furyhawk.lol` wildcard public DNS, a search domain makes single-label Docker service lookups resolve to `101.100.160.113`.
- **Final sync/rollback:** both Docker daemons stopped for final `rsync -aHAX --numeric-ids --delete` of `/mnt/data` and the 21 named volumes; excluded new-prod config fixes (`/mnt/data/traefik/`, `/mnt/data/config/conf.php`, `/mnt/data/prometheus/prometheus.yml`, nextcloud `config/config.php`). Old CT 906 remains stopped with all old data; rollback is stop CT 250, delete `net1`, start CT 906.
- **Validation:** 53/53 hostnames match pre-cutover HTTP status via `.220` and WAN IP; Prometheus targets (`crowdsec`, `prometheus`, `traefik`) up; Nextcloud `occ status` clean; Authentik server/worker healthy; `services_api_server` handled MQTT sensor POSTs after cutover.
- **LAN DNS split-horizon:** both Pi-holes (`.155`, `.240`) now manage `address=/furyhawk.lol/192.168.50.250` alongside `address=/dev.furyhawk.lol/192.168.50.241` via `ansible/Playbooks/pihole.yml`; LAN clients resolve prod hostnames directly to the new edge while public DNS still points at the WAN IP.
- **Swarm hardening applied:** all prod stacks carry `x-swarm-update` update/rollback policy; `services_api_server` waits for `tasks.postgres_db` and has a healthcheck; `monitoring` runs `blackbox-exporter` with 14 HTTP probes + Postgres TCP probe (18 Prometheus targets green). Unused labels/constraints (`edge`, `role`, `searxng.*` labels; Portainer manager constraint; Blackbox manager constraint) were cleaned up.

## Files to add/change

| File | Action | Details |
| --- | --- | --- |
| `scripts/create-lxc-proxmox.sh` | **New (done)** | Idempotent `pct` provisioner with profiles `pihole`, `dev`, `dev-worker`, `prod-manager`, `prod-worker`; Ceph defaults (`ceph_pool` RBD rootfs, `/mnt/pve/cephfs/cloudy-<env>` data mount) with a CephFS-mount guard; OpenTofu `bpg/proxmox` remains an optional future replacement |
| `ansible/Playbooks/proxmox-lxc.yml` | **New (done)** | Bootstrap, Docker install, Swarm init/join, labels, mounts, config copy (`traefik_dynamic_config_file`), disables LXC-template Postfix; `traefik-public` is created by the core stack |
| `ansible/Playbooks/pihole.yml`, `ansible/Playbooks/templates/99-cloudy.conf.j2` | **New (done)** | Pi-hole v6 setup: enables `misc.etc_dnsmasq_d`, sets `dns.upstreams`, installs wildcard `address=/dev.furyhawk.lol/{{ edge_ip }}`; applied idempotently to `.155` (`pihole`) and secondary `.240` (`pihole2`) |
| `ansible/Playbooks/templates/docker-daemon.json.j2` | **New (done)** | Docker log rotation / daemon defaults |
| `ansible/inventory/dev.yml`, `ansible/inventory/prod.yml` | **New (done)** | Node inventory with roles/labels |
| `swarm/core.yml` | **Modify (done)** | Env-driven ACME flags, pinned image, acme bind mount, healthcheck (`/usr/local/bin/traefik`), update_config, resource limits |
| `swarm/traefik/dev_services.yml` | **New (done)** | Dev-only dynamic config (empty) so the dev edge doesn't request prod hostnames via Namecheap DNS-01 |
| `swarm/env/common.env.example`, `dev.env.example`, `prod.env.example` | **New (done)** | Explicit env layout; no dependency on `99profile.sh`; `.gitignore` updated to keep examples only |
| `swarm/.env.example` | **No change** | New vars are documented in `swarm/env/*.env.example` instead |
| `swarm/services.yml`, `authentik.yml`, `docmost.yml`, `nextcloud.yml`, `openwebui.yml`, `prometheus/prometheus.yml` | **Modify (done)** | Removed hardcoded `192.168.50.220` and `.local` routers; use `tasks.<service>` DNS names because Swarm VIP/IPVS fails in unprivileged LXCs (`tasks.postgres_db`, `tasks.nextcloud_db`, `tasks.nextcloud_redis`, `tasks.docmost_redis`, `tasks.openwebui_chromadb`, `tasks.openwebui_ollama`); `authentik-worker` joined `traefik-public` to reach Postgres |
| `makefile` | **Modify** | `ENV ?= dev`, Docker context / remote deploy, provisioning targets, no `git pull` on deploy |
| `README.md`, `AGENTS.md` | **Modify** | LXC topology, DNS/TLS, deploy/runbook notes |
| `swarm/adguardhome.yml`, `swarm/traefik/local_services.yml`, `local_dynamic.yml`, `config/profile.d/99profile.sh` | **Retire/replace** | DNS out of Swarm; unified domain; deploy vars moved to env files |
| `plan/plan-proxmox-lxc.prompt.md` | **New** | This plan |

## Verification

- LXC/config: `pct config <vmid>` (rootfs on `ceph_pool`, `mp0` `/mnt/data` on CephFS), `pvesm status` (`ceph_pool` + `cephfs` active), `ceph -s` HEALTH_OK, inside CT `systemd-detect-virt` -> `lxc`, `findmnt /mnt/data` shows Ceph, `docker info`, `docker node ls`, `docker service ls`.
- DNS: `dig +short app.dev.furyhawk.lol @192.168.50.155` (or the new Pi-hole IP), `dig +short dev.furyhawk.lol @192.168.50.155`, `dig AAAA app.dev.furyhawk.lol @192.168.50.155` (NODATA), `dig @192.168.50.155 example.com` (forwarding), `pihole status`, check `pihole-FTL`/dnsmasq logs for config errors, and confirm the DHCP client resolver.
- TLS: `curl -skvI https://dashboard.dev.furyhawk.lol` (no `-k` once trusted), `openssl s_client -connect ... | openssl x509 -noout -issuer -dates`, verify renewal uses existing `acme.json` after restart.
- Config: `set -a; . swarm/env/dev.env; set +a; docker compose -f swarm/core.yml config` (review interpolation; Swarm-only keys warn in compose, that's expected).
- Rollout: `docker service ps core_traefik --no-trunc`, `docker service logs --since 10m core_traefik`; redeploy after image/flag change; confirm start-first/rollback on an app service.
- End-to-end: port existing `scripts/test.sh` assertions to the dev domain; hit each stack hostname; verify auth middleware and HTTP->HTTPS redirect.
- Restore/rebuild: destroy and recreate dev LXC from IaC, restore `/mnt/data` + acme.json, deploy stack, verify no certificate re-issuance and data intact.
- Scale: add a worker LXC, `docker node ls`, scale a stateless service to 2 replicas, confirm Traefik load-balances (logs / access logs).
- Prod: verify internet vs LAN DNS behavior, cert trust, external port scan shows only intended ports, CrowdSec active, backup restore tested, alerts firing.

## Risks and operational notes

- LXC + Docker Swarm quirks: host kernel modules/sysctls are shared with Proxmox; missing `vxlan`/`br_netfilter`/inotify limits break multi-node overlay. Keep an LXC→VM fallback if kernel isolation is ever needed.
- Unprivileged UID mapping (`100000+uid`) trips up bind mounts; document and verify ownership for `/mnt/data`.
- Swarm volumes are node-local; multi-node portability requires CephFS bind mounts (under `/mnt/data`) or an external stateful LXC on Ceph RBD.
- Ceph is the storage underlay: confirm `ceph_pool` and the CephFS storage are active and HEALTH_OK before provisioning; a Ceph outage takes down all LXC rootfs and `/mnt/data`. Never point Docker `data-root`/overlay2 directly at CephFS.
- DNS is a single point of failure unless paired (OPNsense Unbound or second Pi-hole with the same wildcard); keep it out of Docker. Pi-hole wildcard support is a dnsmasq line, not a UI field; Pi-hole v6 ignores `/etc/dnsmasq.d` unless `misc.etc_dnsmasq_d = true` (or use `misc.dnsmasq_lines`), and Pi-hole DNS blocklists can block app dependencies — allowlist as needed.
- ACME: wildcard requires DNS-01; LE HTTP-01/TLS-ALPN cannot validate private names; rate limits favor one wildcard cert per env; single-writer `acme.json`.
- Docker socket is root-equivalent; treat Traefik host access accordingly and avoid exposing it in prod.
- Secrets currently live in env/profile with weak example defaults; rotate during migration and keep prod secrets out of git.

## Open questions (defaults chosen unless you say otherwise)

- DNS runtime: Pi-hole (default) — reuse existing `.155` if standalone, or a new dedicated `pihole` LXC; OPNsense Unbound only as secondary/fallback (Pi-hole replaces OPNsense as the primary LAN resolver).
- Dev TLS: LE DNS-01 via Namecheap API (default, requires API eligibility + IPv4 egress whitelist) vs local step-ca (no Namecheap dependency).
- Prod domain: `furyhawk.lol` (default) vs a dedicated `prod.furyhawk.lol`.
- Prod cluster: separate Swarm (default) vs joining prod LXC to the existing Swarm with `env` labels.
- Shared storage: decided and live — Ceph in Proxmox: RBD (`ceph_pool`) for LXC rootfs, CephFS (`cephfs`, `/mnt/pve/cephfs`) registered and used for `/mnt/data` (`cloudy-dev` dir created, owned 100000:100000). Still confirm raising `ceph_pool` to size 3/min_size 2 and adding a standby MDS for HA, and whether dev rootfs uses Ceph or local-lvm to save capacity.
- Current `192.168.50.220` host: already an LXC (backup/restore path) vs VM/bare metal (fresh rebuild + data copy).
