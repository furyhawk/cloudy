# Makefile for the project

# Variables

# Environment: selects swarm/env/$(ENV).env; falls back to ./swarm/.env when absent
ENV ?= dev
ENV_FILE ?= ./swarm/env/$(ENV).env
COMMON_ENV_FILE ?= ./swarm/env/common.env
ENV_FILE_NAME = $(notdir $(ENV_FILE))
COMMON_ENV_NAME = $(notdir $(COMMON_ENV_FILE))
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
SERVICE ?=
REPLICAS ?= 1
IMAGE ?=
UPDATE_FLAGS ?=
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
ALL_STACKS ?= core crowdsec services authentik apps nextcloud docmost emqx forgejo homeassistant monitoring nodepad openwebui portainer searxng secondary wekan cinder

# Log window for `logs` / `logs-traefik`, override with `make logs SINCE=30m`
SINCE ?= 10m

# Shell snippets to load stack interpolation variables
LOCAL_ENV = set -a; if [ -f $(COMMON_ENV_FILE) ]; then . $(COMMON_ENV_FILE); fi; if [ -f $(ENV_FILE) ]; then . $(ENV_FILE); else . ./swarm/.env; fi; set +a
REMOTE_ENV = set -a; if [ -f swarm/env/$(COMMON_ENV_NAME) ]; then . swarm/env/$(COMMON_ENV_NAME); fi; if [ -f swarm/env/$(ENV_FILE_NAME) ]; then . swarm/env/$(ENV_FILE_NAME); else . swarm/.env; fi; set +a

# Run a docker command locally (with optional context) or over SSH when SWARM_HOST is set
# Usage: $(call docker_run,service logs --since 10m core_traefik)
docker_run = $(if $(SWARM_HOST),ssh $(SWARM_HOST) 'docker $(1)',docker $(DOCKER_CTX) $(1))

.PHONY: serve down pull deploy-local-core deploy-core remove-core \
	logs-traefik logs-traefik-follow setup-traefik setup-crowdsec \
	deploy-crowdsec register-crowdsec-bouncer enroll-crowdsec deploy-crowdsec-all remove-crowdsec \
	deploy-portainer deploy-swarmpit deploy-services deploy-authentik remove-authentik \
	deploy-apps setup-secondary deploy-secondary deploy-adguardhome deploy-emqx deploy-ghost \
	deploy-librechat deploy-mailserver deploy-openwebui deploy-thelounge deploy-searxng \
	setup-mailserver \
	deploy-docmost deploy-outline deploy-wekan deploy-semaphore deploy-seafile deploy-nextcloud \
	deploy-jellyfin deploy-esphome setup-homeassistant deploy-homeassistant deploy-gitea \
	setup-grafana deploy-grafana setup-prometheus deploy-prometheus deploy-monitoring \
	build-nodepad deploy-nodepad deploy-cinder setup-forgejo deploy-forgejo \
	k8s-provision k8s-setup k8s-up provision-lxc bootstrap pihole \
	sync-stack sync-env deploy-stack update-stack deploy-all remove-stack \
	stack-ls stack-services stack-ps service-ps status logs logs-follow \
	update-service restart-service rollback-service scale-service \
	stack-config validate-stack disk-usage prune-images backup-volume backup-path

# Commands
serve: pull
	@echo "Serving the project..."
	docker compose -f compose.yml up -d --build --pull always
down: pull
	@echo "Stopping the project..."
	docker compose -f compose.yml down --remove-orphans

pull:
	@echo "Pulling the project..."
	git pull

deploy-local-core: pull
	{ \
	echo "Deploying the core stack..." ;\
	set -a ;\
	. ./swarm/.env ;\
	set +a ;\
	docker stack deploy --compose-file ./swarm/local_core.yml core ;\
	}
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
	{ \
	echo "Setting up traefik dynamic config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/config/traefik /mnt/data/traefik && touch /mnt/data/traefik/acme.json && chmod 600 /mnt/data/traefik/acme.json' ;\
		scp ./swarm/traefik/services.yml $(SWARM_HOST):/mnt/data/config/traefik/services.yml ;\
	else \
		mkdir -p /mnt/data/config/traefik /mnt/data/traefik ;\
		[ -f /mnt/data/traefik/acme.json ] || { touch /mnt/data/traefik/acme.json && chmod 600 /mnt/data/traefik/acme.json ; } ;\
		cmp -s ./swarm/traefik/services.yml /mnt/data/config/traefik/services.yml 2>/dev/null || cp ./swarm/traefik/services.yml /mnt/data/config/traefik/services.yml ;\
	fi ;\
	}

setup-crowdsec:
	{ \
	echo "Setting up crowdsec config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/crowdsec /mnt/data/crowdsec/scenarios' ;\
		scp ./swarm/crowdsec/acquis.yaml ./swarm/crowdsec/whitelists.yaml ./swarm/crowdsec/profiles.yaml $(SWARM_HOST):/mnt/data/crowdsec/ ;\
		scp ./swarm/crowdsec/scenarios/http-ai-crawler.yaml ./swarm/crowdsec/scenarios/http-404-persistent.yaml $(SWARM_HOST):/mnt/data/crowdsec/scenarios/ ;\
	else \
		mkdir -p /mnt/data/crowdsec /mnt/data/crowdsec/scenarios ;\
		cmp -s ./swarm/crowdsec/acquis.yaml /mnt/data/crowdsec/acquis.yaml 2>/dev/null || cp ./swarm/crowdsec/acquis.yaml /mnt/data/crowdsec/acquis.yaml ;\
		cmp -s ./swarm/crowdsec/whitelists.yaml /mnt/data/crowdsec/whitelists.yaml 2>/dev/null || cp ./swarm/crowdsec/whitelists.yaml /mnt/data/crowdsec/whitelists.yaml ;\
		cmp -s ./swarm/crowdsec/profiles.yaml /mnt/data/crowdsec/profiles.yaml 2>/dev/null || cp ./swarm/crowdsec/profiles.yaml /mnt/data/crowdsec/profiles.yaml ;\
		cmp -s ./swarm/crowdsec/scenarios/http-ai-crawler.yaml /mnt/data/crowdsec/scenarios/http-ai-crawler.yaml 2>/dev/null || cp ./swarm/crowdsec/scenarios/http-ai-crawler.yaml /mnt/data/crowdsec/scenarios/http-ai-crawler.yaml ;\
		cmp -s ./swarm/crowdsec/scenarios/http-404-persistent.yaml /mnt/data/crowdsec/scenarios/http-404-persistent.yaml 2>/dev/null || cp ./swarm/crowdsec/scenarios/http-404-persistent.yaml /mnt/data/crowdsec/scenarios/http-404-persistent.yaml ;\
	fi ;\
	}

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

# Per-stack deploy targets (all delegate to deploy-stack)
deploy-portainer: STACK := portainer
deploy-portainer: deploy-stack

deploy-swarmpit: STACK := swarmpit
deploy-swarmpit: deploy-stack

deploy-services: STACK := services
deploy-services: deploy-stack

deploy-authentik: STACK := authentik
deploy-authentik: deploy-stack
remove-authentik: STACK := authentik
remove-authentik: remove-stack

deploy-apps: STACK := apps
deploy-apps: deploy-stack

setup-secondary:
	{ \
	echo "Setting up glance config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		scp ./swarm/glance/glance.yml $(SWARM_HOST):/mnt/data/glance.yml ;\
	else \
		cp ./swarm/glance/glance.yml /mnt/data/glance.yml ;\
	fi ;\
	}
deploy-secondary: STACK := secondary
deploy-secondary: setup-secondary deploy-stack

deploy-adguardhome: STACK := adguardhome
deploy-adguardhome: deploy-stack

deploy-emqx: STACK := emqx
deploy-emqx: deploy-stack

deploy-ghost: STACK := ghost
deploy-ghost: deploy-stack

deploy-librechat: STACK := librechat
deploy-librechat: deploy-stack

setup-mailserver:
	{ \
	echo "Setting up mailserver data directories on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/docker-mailserver/maildata /mnt/data/docker-mailserver/mailstate /mnt/data/docker-mailserver/config /mnt/data/docker-mailserver/maillogs' ;\
		if [ -f ./swarm/mailserver/docker-mailserver.env ]; then \
			echo "Syncing mailserver env to $(SWARM_HOST)..." ;\
			ssh $(SWARM_HOST) 'cat > /mnt/data/docker-mailserver/docker-mailserver.env && chmod 600 /mnt/data/docker-mailserver/docker-mailserver.env' < ./swarm/mailserver/docker-mailserver.env ;\
		elif ! ssh $(SWARM_HOST) 'test -f /mnt/data/docker-mailserver/docker-mailserver.env'; then \
			echo "Missing ./swarm/mailserver/docker-mailserver.env and remote /mnt/data/docker-mailserver/docker-mailserver.env." ;\
			echo "Copy docker-mailserver.env.example to swarm/mailserver/docker-mailserver.env and edit it." ;\
			exit 1 ;\
		fi ;\
	else \
		mkdir -p /mnt/data/docker-mailserver/maildata /mnt/data/docker-mailserver/mailstate /mnt/data/docker-mailserver/config /mnt/data/docker-mailserver/maillogs ;\
		if [ -f ./swarm/mailserver/docker-mailserver.env ]; then \
			echo "Syncing mailserver env..." ;\
			cp ./swarm/mailserver/docker-mailserver.env /mnt/data/docker-mailserver/docker-mailserver.env ;\
			chmod 600 /mnt/data/docker-mailserver/docker-mailserver.env ;\
		elif [ ! -f /mnt/data/docker-mailserver/docker-mailserver.env ]; then \
			echo "Missing ./swarm/mailserver/docker-mailserver.env and /mnt/data/docker-mailserver/docker-mailserver.env." ;\
			exit 1 ;\
		fi ;\
	fi ;\
	}

deploy-mailserver: STACK := mailserver
deploy-mailserver: setup-mailserver deploy-stack

deploy-openwebui: STACK := openwebui
deploy-openwebui: deploy-stack

deploy-thelounge: STACK := thelounge
deploy-thelounge: deploy-stack

deploy-searxng: STACK := searxng
deploy-searxng: deploy-stack

deploy-docmost: STACK := docmost
deploy-docmost: deploy-stack

deploy-outline: STACK := outline
deploy-outline: deploy-stack

deploy-wekan: STACK := wekan
deploy-wekan: deploy-stack

deploy-semaphore: STACK := semaphore
deploy-semaphore: deploy-stack

deploy-seafile: STACK := seafile
deploy-seafile: deploy-stack

deploy-nextcloud: STACK := nextcloud
deploy-nextcloud: deploy-stack

deploy-jellyfin: STACK := jellyfin
deploy-jellyfin: deploy-stack

deploy-esphome: STACK := esphome
deploy-esphome: deploy-stack

setup-homeassistant:
	{ \
	echo "Setting up homeassistant config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/config/homeassistant' ;\
		scp ./swarm/homeassistant/configuration.yaml $(SWARM_HOST):/mnt/data/config/homeassistant/configuration.yaml ;\
	else \
		mkdir -p /mnt/data/config/homeassistant ;\
		cmp -s ./swarm/homeassistant/configuration.yaml /mnt/data/config/homeassistant/configuration.yaml 2>/dev/null || cp ./swarm/homeassistant/configuration.yaml /mnt/data/config/homeassistant/configuration.yaml ;\
	fi ;\
	}
deploy-homeassistant: STACK := homeassistant
deploy-homeassistant: setup-homeassistant deploy-stack

deploy-gitea: STACK := gitea
deploy-gitea: deploy-stack

setup-grafana:
	{ \
	echo "Setting up grafana config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/grafana/provisioning/datasources /mnt/data/grafana/provisioning/dashboards /mnt/data/grafana/dashboards' ;\
		scp ./swarm/grafana/grafana.ini $(SWARM_HOST):/mnt/data/grafana/grafana.ini ;\
		scp ./swarm/grafana/provisioning/datasources/prometheus.yml $(SWARM_HOST):/mnt/data/grafana/provisioning/datasources/prometheus.yml ;\
		scp ./swarm/grafana/provisioning/dashboards/default.yml $(SWARM_HOST):/mnt/data/grafana/provisioning/dashboards/default.yml ;\
		scp ./swarm/grafana/dashboards/*.json $(SWARM_HOST):/mnt/data/grafana/dashboards/ ;\
	else \
		mkdir -p /mnt/data/grafana/provisioning/datasources /mnt/data/grafana/provisioning/dashboards /mnt/data/grafana/dashboards ;\
		cmp -s ./swarm/grafana/grafana.ini /mnt/data/grafana/grafana.ini 2>/dev/null || cp ./swarm/grafana/grafana.ini /mnt/data/grafana/grafana.ini ;\
		cmp -s ./swarm/grafana/provisioning/datasources/prometheus.yml /mnt/data/grafana/provisioning/datasources/prometheus.yml 2>/dev/null || cp ./swarm/grafana/provisioning/datasources/prometheus.yml /mnt/data/grafana/provisioning/datasources/prometheus.yml ;\
		cmp -s ./swarm/grafana/provisioning/dashboards/default.yml /mnt/data/grafana/provisioning/dashboards/default.yml 2>/dev/null || cp ./swarm/grafana/provisioning/dashboards/default.yml /mnt/data/grafana/provisioning/dashboards/default.yml ;\
		for f in ./swarm/grafana/dashboards/*.json; do b="$$(basename "$$f")"; cmp -s "$$f" "/mnt/data/grafana/dashboards/$$b" 2>/dev/null || cp "$$f" "/mnt/data/grafana/dashboards/$$b"; done ;\
	fi ;\
	}
deploy-grafana: STACK := grafana
deploy-grafana: setup-grafana deploy-stack

setup-prometheus:
	{ \
	echo "Setting up prometheus config on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/prometheus' ;\
		scp ./swarm/prometheus/prometheus.yml $(SWARM_HOST):/mnt/data/prometheus/prometheus.yml ;\
		scp ./swarm/prometheus/blackbox.yml $(SWARM_HOST):/mnt/data/prometheus/blackbox.yml ;\
	else \
		mkdir -p /mnt/data/prometheus ;\
		cmp -s ./swarm/prometheus/prometheus.yml /mnt/data/prometheus/prometheus.yml 2>/dev/null || cp ./swarm/prometheus/prometheus.yml /mnt/data/prometheus/prometheus.yml ;\
		cmp -s ./swarm/prometheus/blackbox.yml /mnt/data/prometheus/blackbox.yml 2>/dev/null || cp ./swarm/prometheus/blackbox.yml /mnt/data/prometheus/blackbox.yml ;\
	fi ;\
	}
deploy-prometheus: STACK := prometheus
deploy-prometheus: setup-prometheus deploy-stack

deploy-monitoring: STACK := monitoring
deploy-monitoring: setup-grafana setup-prometheus deploy-stack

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
deploy-nodepad: STACK := nodepad
deploy-nodepad: build-nodepad deploy-stack

deploy-cinder: STACK := cinder
deploy-cinder: deploy-stack

setup-forgejo:
	{ \
	echo "Setting up forgejo data volume on host..." ;\
	if [ -n "$(SWARM_HOST)" ]; then \
		ssh $(SWARM_HOST) 'mkdir -p /mnt/data/forgejo/data' ;\
	else \
		mkdir -p /mnt/data/forgejo/data ;\
	fi ;\
	}
deploy-forgejo: STACK := forgejo
deploy-forgejo: setup-forgejo deploy-stack

k8s-provision:
	@echo "Provisioning Kubernetes VMs on Proxmox..."
	bash ./scripts/create-k8s-proxmox.sh

k8s-setup:
	@echo "Applying Kubernetes setup phase..."
	kubectl apply -k ./kubernetes/swarm-converted/phases/setup

k8s-up:
	@echo "Applying Kubernetes up phase..."
	kubectl apply -k ./kubernetes/swarm-converted/phases/up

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

# git submodule update --init --recursive
