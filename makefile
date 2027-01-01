# Makefile for the project

# Variables

# Environment: selects swarm/env/$(ENV).env; falls back to ./swarm/.env when absent
ENV ?= dev
ENV_FILE ?= ./swarm/env/$(ENV).env
COMMON_ENV_FILE ?= ./swarm/env/common.env
ENV_FILE_NAME = $(notdir $(ENV_FILE))
COMMON_ENV_NAME = $(notdir $(COMMON_ENV_FILE))
# Anytype web client (built locally from this anytype-ts release tag)
ANYTYPE_WEB_VERSION ?= v0.58.0
# Optional Docker context for remote deploys (e.g. cloudy-dev)
DOCKER_CONTEXT ?=
DOCKER_CTX := $(if $(DOCKER_CONTEXT),--context $(DOCKER_CONTEXT),)
# SSH target for remote Swarm deploys and config sync; empty uses local Docker
# CLI/context. EDGE_HOST is kept for compatibility and used when SWARM_HOST is unset.
EDGE_HOST ?=
SWARM_HOST ?= $(EDGE_HOST)
# Checkout on the Swarm host used by remote stack sync/deploy
REMOTE_DIR ?= /root/cloudy
PVE_HOST ?=
LXC_PROFILE ?= dev

# Stack selection: STACK matches the stack name and normally swarm/<STACK>.yml
STACK ?= core
STACK_FILE ?= $(if $(filter monitoring,$(STACK)),./swarm/prometheus-grafana.yml,./swarm/$(STACK).yml)
STACK_FILE_NAME = $(notdir $(STACK_FILE))
# Traefik file-provider config synced by setup-traefik (override for dev edge)
TRAEFIK_DYNAMIC_CONFIG ?= ./swarm/traefik/services.yml
SERVICE ?=
REPLICAS ?= 1
IMAGE ?=
UPDATE_FLAGS ?=
DRY_RUN ?= 0
# Opt-in git pull before stack deploys (off by default so local edits deploy as-is)
PULL ?= 0
PULL_DEP := $(if $(filter 1,$(PULL)),pull,)
# Optional --prune on stack deploy (removes services missing from the stack file)
PRUNE ?= 0
PRUNE_FLAG := $(if $(filter 1,$(PRUNE)),--prune,)
# Maintenance helpers
VOLUME ?=
BACKUP_PATH ?=
BACKUP_DIR ?= /root/backups
PRUNE_ALL ?= 0
ALL_STACKS ?= core crowdsec services authentik apps nextcloud docmost emqx forgejo homeassistant monitoring nodepad openwebui portainer searxng secondary wekan cinder weknora affine any

# Log window for `logs` / `logs-traefik`, override with `make logs SINCE=30m`
SINCE ?= 10m

# Shell snippets to load stack interpolation variables
LOCAL_ENV = set -a; if [ -f $(COMMON_ENV_FILE) ]; then . $(COMMON_ENV_FILE); fi; if [ -f $(ENV_FILE) ]; then . $(ENV_FILE); else . ./swarm/.env; fi; set +a
REMOTE_ENV = set -a; if [ -f swarm/env/$(COMMON_ENV_NAME) ]; then . swarm/env/$(COMMON_ENV_NAME); fi; if [ -f swarm/env/$(ENV_FILE_NAME) ]; then . swarm/env/$(ENV_FILE_NAME); else . swarm/.env; fi; set +a

# Run a docker command locally (with optional context) or over SSH when SWARM_HOST is set
# Usage: $(call docker_run,service logs --since 10m core_traefik)
docker_run = $(if $(SWARM_HOST),ssh $(SWARM_HOST) 'docker $(1)',docker $(DOCKER_CTX) $(1))

.PHONY: pull deploy-core remove-core \
	logs-traefik logs-traefik-follow setup-traefik setup-crowdsec \
	deploy-crowdsec register-crowdsec-bouncer enroll-crowdsec deploy-crowdsec-all remove-crowdsec \
	remove-authentik setup-secondary deploy-secondary setup-mailserver deploy-mailserver \
	setup-homeassistant deploy-homeassistant setup-grafana setup-prometheus deploy-monitoring \
	build-nodepad deploy-nodepad setup-forgejo deploy-forgejo setup-searxng deploy-searxng \
	setup-weknora deploy-weknora setup-affine deploy-affine \
	setup-any deploy-any init-any build-anytype-web \
	k8s-provision provision-lxc bootstrap pihole \
	sync-stack sync-env deploy-stack update-stack deploy-all remove-stack \
	stack-ls stack-services stack-ps service-ps status logs logs-follow \
	update-service restart-service rollback-service scale-service \
	stack-config validate-stack disk-usage prune-images backup-volume backup-path \
	repair-swarm-dns lint validate check preflight

# Commands
pull:
	@echo "Pulling the project..."
	git pull

CORE_SETUP := $(if $(or $(SWARM_HOST),$(DOCKER_CONTEXT)),,setup-traefik)
deploy-core: STACK := core
deploy-core: $(CORE_SETUP) deploy-stack

remove-core: STACK := core
remove-core: remove-stack

logs-traefik:
	@echo "Showing Traefik logs since $(SINCE)..."
	@$(call docker_run,service logs --since $(SINCE) core_traefik)

logs-traefik-follow:
	@echo "Following Traefik logs (Ctrl+C to stop)..."
	@$(call docker_run,service logs -f --since $(SINCE) core_traefik)

setup-traefik:
	@SWARM_HOST="$(SWARM_HOST)" TRAEFIK_DYNAMIC_CONFIG="$(TRAEFIK_DYNAMIC_CONFIG)" ./scripts/sync-config.sh traefik

deploy-crowdsec: STACK := crowdsec
deploy-crowdsec: setup-crowdsec deploy-stack

register-crowdsec-bouncer:
	@echo "Registering crowdsec traefik bouncer..."
	@if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "cd $(REMOTE_DIR) && $(REMOTE_ENV) && bash -s" < ./scripts/register-crowdsec-bouncer.sh ;\
	else \
		$(LOCAL_ENV) ;\
		bash ./scripts/register-crowdsec-bouncer.sh ;\
	fi

enroll-crowdsec:
	{ \
	echo "Enrolling CrowdSec in the console..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh -t $(SWARM_HOST) 'cd $(REMOTE_DIR) && $(REMOTE_ENV) && cid=$$(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1) && if [ -z "$$cid" ]; then echo "crowdsec_crowdsec is not running, deploy it first: make deploy-crowdsec"; exit 1; fi && docker exec "$$cid" cscli console enroll --name "$${CROWDSEC_ENROLL_INSTANCE_NAME:-swarm-edge-01}" --tags "$${CROWDSEC_ENROLL_TAGS:-swarm,traefik,production}" "$${CROWDSEC_ENROLL_KEY:?CROWDSEC_ENROLL_KEY is not set in swarm/.env}"' ;\
	else \
		$(LOCAL_ENV) ;\
		cid="$$(docker ps --filter label=com.docker.swarm.service.name=crowdsec_crowdsec -q | head -n1)" ;\
		if [ -z "$$cid" ]; then \
			echo "crowdsec_crowdsec is not running, deploy it first: make deploy-crowdsec" ;\
			exit 1 ;\
		fi ;\
		docker exec "$$cid" cscli console enroll \
			--name "$${CROWDSEC_ENROLL_INSTANCE_NAME:-swarm-edge-01}" \
			--tags "$${CROWDSEC_ENROLL_TAGS:-swarm,traefik,production}" \
			"$${CROWDSEC_ENROLL_KEY:?CROWDSEC_ENROLL_KEY is not set in swarm/.env}" ;\
	fi ;\
	}

deploy-crowdsec-all: deploy-crowdsec register-crowdsec-bouncer deploy-core
	@echo "CrowdSec + bouncer registration + core deploy completed."

remove-crowdsec: STACK := crowdsec
remove-crowdsec: remove-stack

# Per-stack deploy targets (all delegate to deploy-stack).
# Simple stacks are generated explicitly so `make deploy-<stack>` retains its
# STACK variable; special cases below add config/build prerequisites. Deploy
# order matters: core creates traefik-public before consuming stacks.
SIMPLE_DEPLOY_STACKS := adguardhome apps authentik cinder docmost emqx esphome \
	gitea ghost librechat nextcloud openwebui outline portainer seafile \
	semaphore services thelounge wekan

define DEPLOY_STACK_TARGET
deploy-$(1): STACK := $(1)
deploy-$(1): deploy-stack
endef
$(foreach stack,$(SIMPLE_DEPLOY_STACKS),$(eval $(call DEPLOY_STACK_TARGET,$(stack))))

.PHONY: $(SIMPLE_DEPLOY_STACKS:%=deploy-%)
remove-authentik: STACK := authentik
remove-authentik: remove-stack

deploy-secondary: setup-secondary deploy-stack
setup-secondary:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh glance

deploy-mailserver: setup-mailserver deploy-stack
setup-mailserver:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh mailserver

deploy-homeassistant: setup-homeassistant deploy-stack
setup-homeassistant:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh homeassistant

deploy-monitoring: STACK := monitoring
deploy-monitoring: setup-grafana setup-prometheus deploy-stack
setup-grafana:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh grafana

setup-prometheus:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh prometheus

build-nodepad:
	{ \
	echo "Building the nodepad image..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p $(REMOTE_DIR)' ;\
		COPYFILE_DISABLE=1 tar cf - --exclude .git ./swarm/inline.Dockerfile ./swarm/nodepad | ssh $(SWARM_HOST) 'tar xf - -C $(REMOTE_DIR)' ;\
		ssh $(SWARM_HOST) 'cd $(REMOTE_DIR)/swarm && docker build -t nodepad:latest -f ./inline.Dockerfile .' ;\
	else \
		docker $(DOCKER_CTX) build -t nodepad:latest -f ./swarm/inline.Dockerfile ./swarm ;\
	fi ;\
	}
deploy-nodepad: build-nodepad deploy-stack

deploy-forgejo: setup-forgejo deploy-stack
setup-forgejo:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh forgejo

deploy-searxng: STACK := searxng
deploy-searxng: setup-searxng deploy-stack
setup-searxng:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh searxng

deploy-weknora: STACK := weknora
deploy-weknora: setup-weknora deploy-stack
	@echo "Refreshing weknora_frontend nginx upstream..."
	@$(call docker_run,service update --force weknora_frontend >/dev/null)
setup-weknora:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh weknora

deploy-affine: STACK := affine
deploy-affine: setup-affine deploy-stack
setup-affine:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh affine

deploy-any: STACK := any
deploy-any: build-anytype-web setup-any deploy-stack
setup-any:
	@SWARM_HOST="$(SWARM_HOST)" ./scripts/sync-config.sh any

build-anytype-web:
	{ \
	echo "Building the anytype-web image ($(ANYTYPE_WEB_VERSION))..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p $(REMOTE_DIR)' ;\
		COPYFILE_DISABLE=1 tar cf - ./swarm/any/web | ssh $(SWARM_HOST) 'tar xf - -C $(REMOTE_DIR)' ;\
		ssh $(SWARM_HOST) 'cd $(REMOTE_DIR)/swarm/any/web && docker build --build-arg ANYTYPE_WEB_VERSION=$(ANYTYPE_WEB_VERSION) -t anytype-web:local .' ;\
	else \
		docker $(DOCKER_CTX) build --build-arg ANYTYPE_WEB_VERSION=$(ANYTYPE_WEB_VERSION) -t anytype-web:local ./swarm/any/web ;\
	fi ;\
	}

# One-off any-sync network bootstrap: build the init image from the vendored
# upstream templates and generate node keys plus /mnt/data/any_config/etc.
# Idempotent: an existing network ID/node keys under /mnt/data/any_storage are
# reused, only the configs are regenerated from the current env values.
init-any: setup-any
	@echo "Generating any-sync network configs..."
	@if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'cd $(REMOTE_DIR) && $(REMOTE_ENV) && grep -hE "^(ANY_SYNC_|MONGO_CONNECT=|REDIS_URL=|S3_|AWS_ACCESS_KEY_ID=|AWS_SECRET_ACCESS_KEY=|EXTERNAL_LISTEN_HOSTS=)" swarm/env/$(COMMON_ENV_NAME) swarm/env/$(ENV_FILE_NAME) > /mnt/data/any_config/.env && chmod 600 /mnt/data/any_config/.env && docker build --build-arg ANY_SYNC_TOOLS_VERSION="$${ANY_SYNC_TOOLS_VERSION:-v0.8.0}" -t any-sync-init:local -f /mnt/data/any_config/Dockerfile-any-sync-init /mnt/data/any_config && docker run --rm -v /mnt/data/any_config/.env:/code/.env:ro -v /mnt/data/any_config/docker-generateconfig:/code/docker-generateconfig:ro -v /mnt/data/any_config/etc:/code/etc -v /mnt/data/any_storage:/code/storage any-sync-init:local && chmod 700 /mnt/data/any_config/etc /mnt/data/any_storage/docker-generateconfig && chmod 600 /mnt/data/any_config/etc/client.yml /mnt/data/any_config/etc/.aws/credentials' ;\
	else \
		$(LOCAL_ENV) ;\
		grep -hE "^(ANY_SYNC_|MONGO_CONNECT=|REDIS_URL=|S3_|AWS_ACCESS_KEY_ID=|AWS_SECRET_ACCESS_KEY=|EXTERNAL_LISTEN_HOSTS=)" $(COMMON_ENV_FILE) $(ENV_FILE) > /mnt/data/any_config/.env &&\
		chmod 600 /mnt/data/any_config/.env &&\
		docker $(DOCKER_CTX) build --build-arg ANY_SYNC_TOOLS_VERSION="$${ANY_SYNC_TOOLS_VERSION:-v0.8.0}" -t any-sync-init:local -f /mnt/data/any_config/Dockerfile-any-sync-init /mnt/data/any_config &&\
		docker $(DOCKER_CTX) run --rm -v /mnt/data/any_config/.env:/code/.env:ro -v /mnt/data/any_config/docker-generateconfig:/code/docker-generateconfig:ro -v /mnt/data/any_config/etc:/code/etc -v /mnt/data/any_storage:/code/storage any-sync-init:local &&\
		chmod 700 /mnt/data/any_config/etc /mnt/data/any_storage/docker-generateconfig &&\
		chmod 600 /mnt/data/any_config/etc/client.yml /mnt/data/any_config/etc/.aws/credentials ;\
	fi

k8s-provision:
	@echo "Provisioning Kubernetes VMs on Proxmox..."
	bash ./scripts/create-k8s-proxmox.sh

# --- Proxmox LXC migration ---
provision-lxc:
	@echo "Provisioning $(LXC_PROFILE) LXC on $(PVE_HOST)..."
	PVE_HOST="$(PVE_HOST)" ./scripts/create-lxc-proxmox.sh --$(LXC_PROFILE)

bootstrap:
	ansible-playbook -i ansible/inventory/$(ENV).yml ansible/Playbooks/proxmox-lxc.yml

pihole:
	ansible-playbook -i ansible/inventory/$(ENV).yml ansible/Playbooks/pihole.yml

# --- Swarm stack lifecycle ---

# Copy the selected stack file to SWARM_HOST and verify the stack env is present
sync-stack:
	@if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "mkdir -p $(REMOTE_DIR)/swarm/env" ;\
		scp $(STACK_FILE) $(SWARM_HOST):$(REMOTE_DIR)/swarm/$(STACK_FILE_NAME) ;\
		if ! ssh $(SWARM_HOST) "test -f $(REMOTE_DIR)/swarm/env/$(ENV_FILE_NAME) || test -f $(REMOTE_DIR)/swarm/.env"; then \
			echo "Remote env file missing: $(REMOTE_DIR)/swarm/env/$(ENV_FILE_NAME) (or swarm/.env)." ;\
			echo "Copy it first: make sync-env ENV=$(ENV) SWARM_HOST=$(SWARM_HOST)" ;\
			exit 1 ;\
		fi ;\
	fi

# Copy the stack env files to the Swarm host (keeps 0600 permissions)
sync-env:
	@if [ -z "$(SWARM_HOST)" ]; then \
		echo "SWARM_HOST is required, e.g. make sync-env ENV=prod SWARM_HOST=root@192.168.50.250" ;\
		exit 1 ;\
	fi
	@if [ ! -f $(COMMON_ENV_FILE) ]; then echo "Missing $(COMMON_ENV_FILE)" ; exit 1 ; fi
	@if [ ! -f $(ENV_FILE) ]; then echo "Missing $(ENV_FILE)" ; exit 1 ; fi
	ssh $(SWARM_HOST) "mkdir -p $(REMOTE_DIR)/swarm/env && chmod 700 $(REMOTE_DIR)/swarm/env"
	scp $(COMMON_ENV_FILE) $(ENV_FILE) $(SWARM_HOST):$(REMOTE_DIR)/swarm/env/
	ssh $(SWARM_HOST) "chmod 600 $(REMOTE_DIR)/swarm/env/*.env"

ACTION ?= Deploying
deploy-stack: $(PULL_DEP) sync-stack
	@if [ -n "$(SWARM_HOST)" ]; then \
		echo "$(ACTION) stack $(STACK) to $(SWARM_HOST) (ENV=$(ENV))..." ;\
		ssh $(SWARM_HOST) "cd $(REMOTE_DIR) && $(REMOTE_ENV) && docker stack config --compose-file swarm/$(STACK_FILE_NAME) >/dev/null && docker stack deploy $(PRUNE_FLAG) --with-registry-auth --compose-file swarm/$(STACK_FILE_NAME) $(STACK)" ;\
	else \
		echo "$(ACTION) stack $(STACK) (ENV=$(ENV))..." ;\
		$(LOCAL_ENV) ;\
		docker $(DOCKER_CTX) stack config --compose-file $(STACK_FILE) >/dev/null ;\
		docker $(DOCKER_CTX) stack deploy $(PRUNE_FLAG) --with-registry-auth --compose-file $(STACK_FILE) $(STACK) ;\
	fi

# Redeploy/update a stack from the current working tree (no git pull)
update-stack: ACTION := Updating
update-stack: deploy-stack

deploy-all:
	@echo "Deploying stacks to $(if $(SWARM_HOST),$(SWARM_HOST),local) (ENV=$(ENV)): $(ALL_STACKS)"
	@set -e; for s in $(ALL_STACKS); do \
		echo "=== $$s ===" ;\
		$(MAKE) --no-print-directory deploy-$$s ENV=$(ENV) SWARM_HOST=$(SWARM_HOST) EDGE_HOST=$(EDGE_HOST) DOCKER_CONTEXT=$(DOCKER_CONTEXT) PULL=$(PULL) PRUNE=$(PRUNE) ;\
	done

remove-stack:
	@echo "Removing stack $(STACK)..."
	@$(call docker_run,stack rm $(STACK))

stack-ls:
	@$(call docker_run,stack ls)

stack-services:
	@echo "Services in stack $(STACK)..."
	@$(call docker_run,stack services $(STACK))

stack-ps:
	@echo "Tasks in stack $(STACK)..."
	@$(call docker_run,stack ps $(STACK) --no-trunc)

service-ps:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make service-ps STACK=core SERVICE=traefik"; exit 1; fi
	@$(call docker_run,service ps $(STACK)_$(SERVICE) --no-trunc)

status:
	@echo "Nodes:"
	@$(call docker_run,node ls)
	@echo "Stacks:"
	@$(call docker_run,stack ls)
	@echo "Services:"
	@$(call docker_run,service ls)

logs:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make logs STACK=core SERVICE=traefik"; exit 1; fi
	@$(call docker_run,service logs --since $(SINCE) $(STACK)_$(SERVICE))

logs-follow:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make logs-follow STACK=core SERVICE=traefik"; exit 1; fi
	@$(call docker_run,service logs -f --since $(SINCE) $(STACK)_$(SERVICE))

update-service:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make update-service STACK=core SERVICE=traefik"; exit 1; fi
	@echo "Force-updating $(STACK)_$(SERVICE)..."
	@$(call docker_run,service update --force $(if $(IMAGE),--image $(IMAGE),) $(UPDATE_FLAGS) $(STACK)_$(SERVICE))

restart-service: update-service

rollback-service:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make rollback-service STACK=core SERVICE=traefik"; exit 1; fi
	@echo "Rolling back $(STACK)_$(SERVICE)..."
	@$(call docker_run,service rollback $(STACK)_$(SERVICE))

scale-service:
	@if [ -z "$(SERVICE)" ]; then echo "SERVICE is required, e.g. make scale-service STACK=apps SERVICE=whoami REPLICAS=0"; exit 1; fi
	@$(call docker_run,service scale $(STACK)_$(SERVICE)=$(REPLICAS))

stack-config: sync-stack
	@if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "cd $(REMOTE_DIR) && $(REMOTE_ENV) && docker stack config --compose-file swarm/$(STACK_FILE_NAME)" ;\
	else \
		$(LOCAL_ENV) ;\
		docker $(DOCKER_CTX) stack config --compose-file $(STACK_FILE) ;\
	fi

validate-stack: sync-stack
	@if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "cd $(REMOTE_DIR) && $(REMOTE_ENV) && docker stack config --compose-file swarm/$(STACK_FILE_NAME) >/dev/null" ;\
	else \
		$(LOCAL_ENV) ;\
		docker $(DOCKER_CTX) stack config --compose-file $(STACK_FILE) >/dev/null ;\
	fi
	@echo "Stack $(STACK) configuration is valid."

disk-usage:
	@$(call docker_run,system df)

prune-images:
	@echo "Pruning unused images$(if $(filter 1,$(PRUNE_ALL)), (including unused tagged images),) on $(if $(SWARM_HOST),$(SWARM_HOST),this host)..."
	@echo "Volumes are never pruned by this target."
	@$(call docker_run,image prune -f $(if $(filter 1,$(PRUNE_ALL)),-a,))

backup-volume:
	@if [ -z "$(VOLUME)" ]; then echo "VOLUME is required, e.g. make backup-volume VOLUME=wekan_ferretdb_data"; exit 1; fi
	@set -e; ts=$$(date +%Y%m%d-%H%M%S); file="$(VOLUME)-$$ts.tgz"; \
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "mkdir -p $(BACKUP_DIR)" ;\
		ssh $(SWARM_HOST) "docker run --rm -v $(VOLUME):/data:ro -v $(BACKUP_DIR):/backup alpine:latest tar czf /backup/$$file -C /data ." ;\
	else \
		mkdir -p $(BACKUP_DIR) ;\
		docker $(DOCKER_CTX) run --rm -v $(VOLUME):/data:ro -v $(BACKUP_DIR):/backup alpine:latest tar czf /backup/$$file -C /data . ;\
	fi; \
	echo "Backed up volume $(VOLUME) to $(BACKUP_DIR)/$$file"

backup-path:
	@if [ -z "$(BACKUP_PATH)" ]; then echo "BACKUP_PATH is required, e.g. make backup-path BACKUP_PATH=/mnt/data/nextcloud"; exit 1; fi
	@set -e; ts=$$(date +%Y%m%d-%H%M%S); name=$$(basename "$(BACKUP_PATH)"); parent=$$(dirname "$(BACKUP_PATH)"); file="$$name-$$ts.tgz"; \
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) "mkdir -p $(BACKUP_DIR) && tar czf '$(BACKUP_DIR)/$$file' -C '$$parent' '$$name'" ;\
	else \
		mkdir -p $(BACKUP_DIR) && tar czf "$(BACKUP_DIR)/$$file" -C "$$parent" "$$name" ;\
	fi; \
	echo "Backed up $(BACKUP_PATH) to $(BACKUP_DIR)/$$file"

# Detect missing Swarm service DNS records (e.g. after a node rejoin) and
# force-update the affected services to republish their endpoints.
repair-swarm-dns:
	@if [ -n "$(SWARM_HOST)" ]; then \
	scp -q scripts/repair-swarm-dns.sh $(SWARM_HOST):/usr/local/sbin/repair-swarm-dns.sh && \
	ssh $(SWARM_HOST) "chmod 0755 /usr/local/sbin/repair-swarm-dns.sh && DRY_RUN=$(DRY_RUN) /usr/local/sbin/repair-swarm-dns.sh" ;\
	else \
	DRY_RUN=$(DRY_RUN) ./scripts/repair-swarm-dns.sh ;\
	fi

# --- Repository validation (no Docker/SSH required) ---

lint:
	@bash ./scripts/check/lint.sh

validate:
	@python3 ./scripts/check/validate-traefik-config.py
	@python3 ./scripts/check/check-env-contract.py
	@python3 ./scripts/check/check-swarm-conventions.py
	@bash ./scripts/check/validate-all-stacks.sh

check: lint validate
	@bash ./scripts/check/check-secrets.sh

preflight:
	@bash ./scripts/check/preflight-config.sh

# git submodule update --init --recursive
