# Archive index

This directory holds retired infrastructure code kept for history and rollback reference. Active deployment code lives in `swarm/`, `ansible/`, `cluster/`, `scripts/`, `webhook/` and `src/`. Do not deploy from `archive/`.

## `legacy-compose/`
- Old local Docker Compose path (`compose.yml` was retired with the deleted `compose/` tree).
- Compose-only scripts (`build.sh`, `init.sh`, `cleanup.sh`, `cert.sh`, `host.sh`, `encode.sh`, `requests.sh`, `wait.sh`, `travis.sh`, `test.sh`, `color.sh`, `vackup.sh`, `backup.sh`, `restore.sh`, tteck/Proxmox helpers, DigitalOcean/Swarm demo scripts).
- Old `test/` sample stacks.

## `swarm-legacy/`
- Standalone `grafana.yml` and `prometheus.yml` (superseded by `swarm/prometheus-grafana.yml` / `monitoring` stack).
- `swarmpit.yml`, `swarmprom.yml`, `registry.yml` (not part of the active production stacks).
- `traefik/local_services.yml` and `traefik/local_dynamic.yml` (unreferenced local Traefik examples).
- Upstream Nextcloud Compose/nginx sample files and duplicate Seafile sample manifests (canonical stacks are `swarm/nextcloud.yml` and `swarm/seafile.yml`).

## `ansible-legacy/`
- Legacy roles/playbooks (`ansible-role-oh-my-zsh`, `Docker-Portainer`, `File-Copy`, `Multi-OS-Update`, `talos`).
- Old inventories (`01-physical.yml`, `02-virtual.yml`, `02-dev-inventory.yml`) and `update-apt.yml`.
- Old RKE2 bootstrap shell scripts (`rke2.sh`, `longhorn.sh`); use `ansible/rke2/site.yaml` and its roles.

## `cluster-legacy/`
- Kubernetes migration artifacts (`swarm-converted/`, `kubernetes-swarm-converted/`, `verify.yaml`, `rancher-cleanup.yaml`).
- Upstream/reference files: `code-server` chart (canonical chart is `cluster/coder-chart`), PostgreSQL Traefik values dump, insecure Kubernetes dashboard manifest, and `nginx_ingress_test`.
