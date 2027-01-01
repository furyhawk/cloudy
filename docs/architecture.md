# Cloudy Architecture

Self-hosted architecture: Docker Swarm stacks on Proxmox LXCs, fronted by Traefik with Let's Encrypt certificates, CrowdSec protection, Authentik SSO, and split-horizon DNS via Pi-hole.

> Prefer a visual version? Open the [hosted architecture overview](https://furyhawk.github.io/cloudy/architecture.html) for a presentation-ready overview with an interactive service map.

```mermaid
flowchart TB
    subgraph INTERNET["Public internet"]
        CLIENTS["Remote users"]
        PUBDNS["Public DNS: *.furyhawk.lol<br/>A record -> WAN IP"]
        LE["Let's Encrypt ACME<br/>DNS-01 via Namecheap API"]
    end

    subgraph LAN["Home LAN - 192.168.50.0/24"]
        OPN["OPNsense .1<br/>gateway / DNAT / DHCP"]
        PH1["Pi-hole primary .155 pi.local<br/>wildcard furyhawk.lol -> .250<br/>wildcard dev.furyhawk.lol -> .241"]
        PH2["Pi-hole secondary .240<br/>LXC 240"]
        LANHOSTS["LAN hosts outside Swarm<br/>Home Assistant .50 · Xiaozhi .44<br/>RAG/AI .158 .232 .233 .239 · Coco .178"]
    end

    subgraph PVE["Proxmox cluster norfolk"]
        DC00["dc00 .210"]
        DC09["dc09 .209"]
        DC10["dc10 .211"]
        STORAGE["Ceph: ceph_pool RBD rootfs<br/>cephfs mounted /mnt/data<br/>CIFS media mounted /var/media"]
        LEGACY["LXC 906 legacy prod<br/>stopped, onboot=0 (rollback)"]
    end

    subgraph PROD["Production Docker Swarm - furyhawk.lol"]
        MGR["cloudy-prod-01 - LXC 250 on dc00<br/>.250 manager/leader + .220 alias · 4c/16G"]
        WRK["cloudy-prod-02 - LXC 251 on dc00<br/>.251 worker · 4c/8G"]

        subgraph EDGE["Edge and security"]
            TRAEFIK["Traefik v3.8.3<br/>:80 :443 :25 :587 :993 :995 :1883 :8083 :8084 :8033<br/>Swarm label provider + file provider"]
            BOUNCER["traefik-bouncer<br/>forwardAuth on https"]
            CS["CrowdSec LAPI<br/>traefik collection + CrowdSec DB"]
            SP["socket-proxy<br/>Docker socket RO"]
        end

        subgraph IDS["Identity and shared core"]
            AUTH["Authentik server/worker<br/>authentik.furyhawk.lol"]
            API["api_server<br/>api.furyhawk.lol"]
            PG["postgres_db<br/>tasks.postgres_db :5432"]
            S3["RustFS S3<br/>s3 / storage / drive"]
            OSRM["osrm-backend<br/>osrm.furyhawk.lol"]
            OPS["Dozzle log · whoami · gantry dashboard<br/>swarm-cronjob"]
        end

        subgraph APPS["Application stacks"]
            APPS_A["apps stack<br/>media · bin/paste · note/n · cheat · mesh<br/>fin · bai · stock · adminer/dbadmin · site blog/apex/resume"]
            APPS_B["Stateful stacks<br/>nextcloud cloud · docmost doc · openwebui bot<br/>searxng search · emqx mqtt/broker/mqttx · wekan board<br/>weknora kb · affine affine · nodepad pad · cinder cinder<br/>forgejo forge · homeassistant ha<br/>secondary home/cook/speed/linx/terminal/whisper"]
            OPTIONAL["Optional stack files<br/>portainer · librechat · mailserver · seafile<br/>outline · ghost · gitea · semaphore · esphome<br/>adguardhome · thelounge"]
        end

        subgraph MON["Monitoring"]
            PROM["Prometheus :9090<br/>prometheus.furyhawk.lol"]
            GRAF["Grafana<br/>grafana.furyhawk.lol"]
            NODE["node-exporter (global on both nodes)"]
            BB["blackbox-exporter<br/>HTTPS/TCP probes via Pi-hole DNS"]
        end

        NET["Overlay networks<br/>traefik-public · per-stack internal networks"]
        DATA["Host paths on CephFS /mnt/data<br/>configs · DB data · traefik/acme.json<br/>prometheus · grafana · /var/media media"]
    end

    subgraph DEV["Dev Swarm - dev.furyhawk.lol"]
        DEVHOST["cloudy-dev-01 - LXC 241 on dc10<br/>.241 manager · 4c/12G"]
        DEVCORE["core stack: Traefik + gantry + cronjob<br/>empty dev_services.yml · no CrowdSec"]
    end

    subgraph TOOLING["Operator tooling"]
        REPO["makefile targets · scripts/check<br/>Ansible playbooks · GitHub Actions CI"]
        LOCAL["Local-only: webhook/ Flask · src/ Streamlit"]
    end

    CLIENTS --> PUBDNS --> OPN
    OPN -->|"DNAT 443 / 80 / mail / MQTT / WS"| TRAEFIK
    OPN -.->|"DHCP DNS"| PH1
    OPN -.-> PH2
    PH1 -.->|"split-horizon prod"| TRAEFIK
    PH1 -.->|"dev wildcard"| DEVCORE
    PH2 -.-> TRAEFIK

    TRAEFIK -->|"https entrypoint middleware"| BOUNCER --> CS
    CS -->|"tcp://tasks.socket-proxy:2375"| SP
    TRAEFIK -->|"authentik-fwd@file"| AUTH
    TRAEFIK -->|"ACME DNS-01"| LE
    TRAEFIK -->|"Swarm labels"| API
    TRAEFIK -->|"Swarm labels"| APPS_A
    TRAEFIK -->|"Swarm labels"| APPS_B
    TRAEFIK -->|"Swarm labels"| OPTIONAL
    TRAEFIK -->|"file provider services.yml"| LANHOSTS
    TRAEFIK -->|"metrics :8082"| PROM

    AUTH --> PG
    API --> PG
    APPS_B -->|"tasks.* DNS"| PG
    APPS_A -->|"tasks.* DNS + S3"| S3
    APPS_A --> DATA
    APPS_B --> DATA

    GRAF --> PROM
    PROM --> NODE
    PROM --> BB
    BB -.->|"DNS via Pi-hole"| PH1

    MGR --- WRK
    DC00 --> MGR
    DC00 --> WRK
    DC10 --> DEVHOST
    DC10 --> PH2
    DATA --> STORAGE
    MGR --> DATA
    WRK --> DATA
    REPO -.->|"SSH deploy via make"| MGR
    REPO -.-> DEVHOST
```

## Key architectural points

- **Edge**: Traefik runs on the manager (`cloudy-prod-01`) with host-mode ports for HTTP/HTTPS, mail (25/587/993/995), MQTT (1883/8083/8084), and Xiaozhi WS (8033). It discovers Swarm apps via labels (`traefik-public` overlay) and non-Swarm LAN hosts via `/mnt/data/config/traefik/services.yml`.
- **TLS**: Let's Encrypt via Namecheap DNS-01; ACME state is stored at `/mnt/data/traefik/acme.json`.
- **Security and identity**: the CrowdSec bouncer is applied globally on the HTTPS entrypoint; Authentik forward-auth (`authentik-fwd@file`) protects admin and SSO apps; dashboard, Prometheus, and Grafana use basic auth.
- **DNS**: split-horizon — both Pi-holes resolve `furyhawk.lol` to `192.168.50.250` and `dev.furyhawk.lol` to `192.168.50.241` inside the LAN; public DNS still resolves to the WAN IP.
- **Networking**: Swarm VIP/IPVS is not available in unprivileged LXCs, so inter-service traffic uses `tasks.<service>` DNS names on shared overlay networks.
- **State**: `/mnt/data` is CephFS shared by prod LXCs; `/var/media` is the CIFS media share. Per-stack databases, Redis, and vector stores (for example nextcloud `db`/`redis`, openwebui `ollama`/`chromadb`, weknora/affine Postgres+Redis) are internal services.
- **Dev**: `cloudy-dev-01` is a separate Swarm on `dc10` (`.241`) with a deliberately empty services config and no CrowdSec, avoiding prod certificate/rate-limit traffic.
- **Operations**: the `makefile`, `scripts/check/`, Ansible playbooks, and GitHub Actions CI validate and deploy over SSH; `webhook/` and `src/` are local-only apps.

## Source of truth

| Area | Files |
| --- | --- |
| Swarm deployment order and hosts | [`README.md`](../README.md), [`makefile`](../makefile) |
| Production stack definitions | [`swarm/`](../swarm/) — `core.yml`, `crowdsec.yml`, `services.yml`, `apps.yml`, `authentik.yml`, `nextcloud.yml`, `docmost.yml`, `emqx.yml`, `forgejo.yml`, `homeassistant.yml`, `prometheus-grafana.yml`, `nodepad.yml`, `openwebui.yml`, `portainer.yml`, `searxng.yml`, `secondary.yml`, `wekan.yml`, `cinder.yml`, `weknora.yml`, `affine.yml` |
| Traefik file-provider routes (LAN hosts) | [`swarm/traefik/services.yml`](../swarm/traefik/services.yml), [`swarm/traefik/dev_services.yml`](../swarm/traefik/dev_services.yml) |
| Environment contract | [`swarm/env/common.env.example`](../swarm/env/common.env.example), [`swarm/env/prod.env.example`](../swarm/env/prod.env.example), [`swarm/env/dev.env.example`](../swarm/env/dev.env.example) |
| Proxmox LXC provisioning | [`scripts/create-lxc-proxmox.sh`](../scripts/create-lxc-proxmox.sh), [`ansible/Playbooks/proxmox-lxc.yml`](../ansible/Playbooks/proxmox-lxc.yml) |
| Live host runbook | [`.github/skills/cloudy-swarm/SKILL.md`](../.github/skills/cloudy-swarm/SKILL.md) |
