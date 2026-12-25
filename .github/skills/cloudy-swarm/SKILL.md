---
name: cloudy-swarm
description: Inspect, debug, and deploy this repository's Docker Swarm stacks on the live host over SSH. Use when asked to check services, logs, health, container data, or deploy/update stacks on cloudy.
---

# Cloudy Swarm Host

This Mac has no Docker CLI. The live Docker Swarm runs on `cloudy.local` (`192.168.50.220`, user `user`) and is managed over SSH.

## Connection and layout

- SSH into the host: `ssh cloudy.local`
- Repository checkout on the host: `~/cloudy`
- Stack interpolation environment: `~/cloudy/swarm/.env`
- Host `/var/lib/docker` requires root, so use throwaway containers to read volumes and databases.
- No temporary files or helpers need to stay on the host after debugging.

## Deploying a changed stack file

Copy the edited file to the host checkout, then deploy with the stack environment sourced:

```bash
scp swarm/<stack>.yml cloudy.local:~/cloudy/swarm/<stack>.yml
ssh cloudy.local 'cd ~/cloudy && set -a && . ./swarm/.env && set +a && docker stack deploy --compose-file ./swarm/<stack>.yml <stack>'
```

Do not use `make deploy-<stack>` for an uncommitted edit: it runs `git pull` first.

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
