# any-sync (Anytype self-hosted network)

`swarm/any.yml` is the Swarm conversion of the upstream
[any-sync-dockercompose](https://github.com/anyproto/any-sync-dockercompose)
stack: three sync nodes, coordinator, filenode, consensusnode, netcheck,
MongoDB, Redis, Garage, the Anytype CLI bot API and a browser-hosted Anytype
web client.

## Bootstrap (first deploy)

1. Fill the `ANY_SYNC_*` block in `swarm/env/common.env` plus
   `EXTERNAL_LISTEN_HOSTS` in `swarm/env/<env>.env`, then sync the env:
   `make sync-env ENV=prod SWARM_HOST=root@192.168.50.250`
2. Generate node keys and configs on the data node (builds `any-sync-init:local`
   from `Dockerfile-any-sync-init` and writes `/mnt/data/any_config/etc`):
   `make init-any ENV=prod SWARM_HOST=root@192.168.50.250`
3. Deploy the stack (`build-anytype-web` and `setup-any` run first):
   `make deploy-any ENV=prod SWARM_HOST=root@192.168.50.250`
4. Import the generated client config into the Anytype app:
   `scp root@192.168.50.250:/mnt/data/any_config/etc/client.yml .`
5. Create API keys for the bot account, e.g.:
   `docker exec $(docker ps -qf label=com.docker.swarm.service.name=any_anytype-cli) anytype auth apikey create my-key --all-spaces --read-write`

The coordinator applies `/etc/any-sync-coordinator/network.yml` once on start
(`any-sync-confapply -e`) and records
`/mnt/data/any_storage/networkStore/any-sync-coordinator/.network-conf-applied`.
Delete that marker and run
`make update-service STACK=any SERVICE=any-sync-coordinator SWARM_HOST=root@192.168.50.250`
to publish a new network-config epoch (for example after changing
`EXTERNAL_LISTEN_HOSTS` or the node addresses).

`make init-any` is idempotent: `init.sh` reuses the existing network ID, node
keys and accounts in `/mnt/data/any_storage/docker-generateconfig` and only
regenerates the configs from the current env values.

## Host paths

| Host path | Mounted as |
| --- | --- |
| `/mnt/data/any_config/etc` | generated `any-sync-*` configs, `.aws/credentials`, `client.yml` |
| `/mnt/data/any_config/docker-generateconfig` | vendored init scripts and templates (init only) |
| `/mnt/data/any_config/garage/garage.toml` | Garage config |
| `/mnt/data/any_storage/docker-generateconfig` | network ID, node/account keys, `nodes.yml` for netcheck |
| `/mnt/data/any_storage/{mongo-1,redis,garage}` | database and object storage state |
| `/mnt/data/any_storage/networkStore/*`, `any-sync-node-*`, `anyStorage/*` | daemon state |
| `/mnt/data/any_storage/{anytype-cli,anytype-cli-config}` | bot account and CLI settings |
| `/mnt/data/any_storage/anytype-web` | web client middleware data (`~/.config/anytype`, account + synced spaces) |
| `/mnt/data/any_storage/{anytype-web-state,anytype-web-uploads}` | web client `~/.anytype` and browser upload temp files |

## Networking and caveats

- p2p ports (`ANY_SYNC_*_PORT` TCP and `ANY_SYNC_*_QUIC_PORT` UDP) are published
  with `mode: host` on the data node, and the daemons are pinned there, so LAN
  clients reach them without DNAT. `EXTERNAL_LISTEN_HOSTS` is the advertise
  address baked into `client.yml`; add a public hostname and the matching
  OPNsense forwards, then rerun `make init-any` + the network-config epoch
  refresh, to serve clients outside the LAN.
- Container-to-container addresses use `tasks.any_<service>` DNS names because
  Swarm VIP/IPVS is unavailable in unprivileged Proxmox LXCs.
- The Anytype web client is served at `https://any.<domain>` and the Anytype
  CLI HTTP API at `https://any-api.<domain>` (still API-key authenticated);
  the CLI's gRPC/gRPC-Web ports (31010/31011) stay container-local.
- The web client (`anytype-web`, image `anytype-web:local`) is not an official
  Anytype artifact: upstream only ships the browser client as a Vite dev server
  (`anytype-ts` `scripts/start-web.js`). `make build-anytype-web` builds the
  `build:web` bundle plus the `anytype-heart` `anytypeHelper` middleware from
  the `ANYTYPE_WEB_VERSION` release tag (`v0.58.0` by default) and
  [swarm/any/web/server.mjs](web/server.mjs) replaces the dev server: it serves
  `dist-web`, proxies gRPC-Web to the local helper
  (`ANYTYPE_GRPCWEB_ALLOWED_ORIGINS=https://any.<domain>`), keeps the
  `/api/web-upload` endpoint the browser needs for file attachments and serves
  the generated `client.yml` at `/client.yml`.
- The web bundle needs its gRPC-Web origin, data path and network config, so
  `server.mjs` seeds `index.html` with `anytype_serverAddress` (this origin),
  `anytype_dataPath` (`/root/.config/anytype/data`) and, when
  `/etc/anytype/client.yml` is mounted, `anytype_networkConfig`
  (`{mode: Custom, path: /etc/anytype/client.yml}`). That is what makes
  "I am new here" / "I already have a Key" create and open the account on this
  self-hosted network; the web-mode settings popup cannot upload a network
  config itself (`moveNetworkConfig` is desktop-only). The same file is
  downloadable from `https://any.<domain>/client.yml` for the desktop and mobile
  apps.
- Both accounts are separate: the web client (`any_storage/anytype-web`) and
  the CLI bot (`any_storage/anytype-cli`) each have their own vault.
- `anytype-ts` is published under the Any Source Available License 1.0:
  personal/non-commercial use only, and the source is cloned from upstream at
  build time rather than vendored here. The bundle keeps upstream's Sentry DSN
  and Spark onboarding endpoint defaults, same as the desktop app.
- `make build-anytype-web` needs ~3 GB of free space on the build host and pulls
  `oven/bun:1.5.0-debian`, the pinned `anytype-ts` tag, the `anytype-heart`
  `js_v<middleware.version>_linux-amd64` release asset, protoc 23.4 and the
  `node:22-bookworm-slim` runtime image.
- `make init-any` passes only the `ANY_SYNC_*`, `MONGO_CONNECT`, `REDIS_URL`,
  `S3_*`, `AWS_*` and `EXTERNAL_LISTEN_HOSTS` env entries to the init container,
  and `init.sh` substitutes them into the generated configs with `perl`. Keep
  those values free of `&`, `|`, `\` and `@`, and keep each `ANY_SYNC_*_HOST`
  /`*_PORT` entry above the `*_ADDRESSES` entries that reference it.
- `S3_REGION` must match `garage.toml`, and `MONGO_CONNECT`/`REDIS_URL` must
  match the mongo/redis ports in `swarm/any.yml`.
- The upstream MinIO→Garage migration services (`s3-guard`, `minio-legacy`,
  `s3-migrate`) are not part of the Swarm stack: this deployment starts on
  Garage.

## Access control

any-sync has **no admin panel, user directory or registration allowlist**:
anybody who can reach the nodes and has `client.yml` can create their own
account and spaces, and on an Anytype network there is no membership service.
Membership is per space inside the app (the space owner/admin invites members
and approves join requests, see the ACL roles in any-sync). What this stack
does to control access:

- `https://any.<domain>` (web client **and** `/client.yml`) is gated by
  `authentik-fwd@file`, so only users allowed by Authentik can open the client
  or download the network config. This matters because the container runs a
  single shared `anytypeHelper` vault for every browser session — do not expose
  the host without the middleware.
- `https://any-api.<domain>` is protected by anytype-cli API keys only (no
  registration path); add `admin-auth@swarm` or an IP allowlist there if you
  want it off the internet.
- The p2p ports are published on the data node only and are not DNAT'd on
  OPNsense, so clients outside the LAN cannot join even with the config file.
- Coordinator `ANY_SYNC_COORDINATOR_DEFAULT_LIMITS_*` and
  `ANY_SYNC_FILENODE_DEFAULT_LIMIT` cap per-space members, shared spaces and
  per-account storage; lower them to bound what a new account can do.

## Provenance

`Dockerfile-any-sync-init`, `docker-generateconfig/` and `garage.toml` come
from anyproto/any-sync-dockercompose (MIT, see
`LICENSE.any-sync-dockercompose.md`); `garage.toml` only changes
`rpc_public_addr` to the Swarm tasks DNS name, and the `%AWS_*%` credentials
template is kept as `aws-credentials.example` (placeholder only) so the
secret-path scan does not flag it, with `init.sh` writing it to
`.aws/credentials` at bootstrap.
