# =============================================================================
# praxova-agent-framework — Build & Deploy Pipeline
# =============================================================================
# Usage:
#   make              → show this help
#   make build        → build all container images + tarballs
#   make deploy       → build + deploy to VM 110
#   make deploy-only  → deploy without rebuilding (use existing tarballs)
#   make full         → full sequence from scratch (build → deploy → pull model)
#
# Override variables on the command line:
#   make deploy TAG=v1.2.0
#   make deploy HOST=packer@10.0.0.52
#   make deploy ENV_FILE=/path/to/other.env
# =============================================================================

# ── Project root (this Makefile lives here) ──────────────────────────────────
PROJECT_DIR := $(shell pwd)

# ── Remote host ───────────────────────────────────────────────────────────────
HOST     := packer@10.0.0.51
HOST_IP  := 10.0.0.51

# ── Image tag — auto-derived from git, overridable ───────────────────────────
TAG := $(shell git describe --tags --always 2>/dev/null || echo "dev")

# ── Paths ─────────────────────────────────────────────────────────────────────
SCRIPTS_DIR   := $(PROJECT_DIR)/scripts
ARTIFACTS_DIR := $(PROJECT_DIR)/build/artifacts
ENV_FILE      := $(PROJECT_DIR)/.env
ENV_EXAMPLE   := $(PROJECT_DIR)/.env.example

# ── Required .env keys (checked before every deploy) ─────────────────────────
REQUIRED_ENV_KEYS :=

# ── LLM model source for make pull-model: exactly one of URL or local path ──
LLM_MODEL_URL ?=
LLM_MODEL_PATH ?=
LLM_MODEL_SHA256 ?=

# ── Colour helpers ────────────────────────────────────────────────────────────
RESET  := \033[0m
BOLD   := \033[1m
GREEN  := \033[32m
YELLOW := \033[33m
RED    := \033[31m
CYAN   := \033[36m

# =============================================================================
# Help (default target)
# =============================================================================
.DEFAULT_GOAL := help

.PHONY: help
help:
	@printf "$(BOLD)praxova-agent-framework pipeline$(RESET)  TAG=$(TAG)  HOST=$(HOST)\n\n"
	@printf "$(BOLD)CORE TARGETS$(RESET)\n"
	@printf "  $(GREEN)make build$(RESET)               Build all images + save tarballs\n"
	@printf "  $(GREEN)make build-skip-llm$(RESET)      Build but skip the LLM server image\n"
	@printf "  $(GREEN)make build-all$(RESET)            Build containers + tool server\n"
	@printf "  $(GREEN)make build-toolserver$(RESET)    Build tool server on Windows build VM\n"
	@printf "  $(GREEN)make build-toolserver-msi$(RESET)  Build tool server + MSI + Setup EXE\n"
	@printf "  $(GREEN)make deploy$(RESET)              build then deploy to VM 110\n"
	@printf "  $(GREEN)make deploy-only$(RESET)         Deploy existing tarballs (no rebuild)\n"
	@printf "  $(GREEN)make deploy-skip-llm$(RESET)     Deploy without reloading LLM server image\n"
	@printf "  $(GREEN)make ship$(RESET)                Build + deploy, skip LLM server (daily workflow)\n"
	@printf "  $(GREEN)make full$(RESET)                Full from-scratch sequence\n"
	@printf "\n$(BOLD)MODEL$(RESET)\n"
	@printf "  $(GREEN)make pull-model$(RESET)          Put a GGUF model in the LLM volume (LLM_MODEL_URL=... or LLM_MODEL_PATH=...)\n"
	@printf "\n$(BOLD)INFRA CHECKS$(RESET)\n"
	@printf "  $(GREEN)make verify-gpu$(RESET)          Check nvidia-smi + CUDA container on remote\n"
	@printf "  $(GREEN)make ping$(RESET)                SSH connectivity check\n"
	@printf "  $(GREEN)make status$(RESET)              docker compose ps on remote\n"
	@printf "  $(GREEN)make logs$(RESET)                Tail last 50 lines from all services\n"
	@printf "  $(GREEN)make logs-portal$(RESET)         Tail admin-portal logs\n"
	@printf "  $(GREEN)make logs-agent$(RESET)          Tail agent-helpdesk-01 logs\n"
	@printf "\n$(BOLD)ENV$(RESET)\n"
	@printf "  $(GREEN)make env-check$(RESET)           Validate .env has all required keys\n"
	@printf "  $(GREEN)make env-init$(RESET)            Copy .env.example to .env if missing\n"
	@printf "\n$(BOLD)LOCAL STACK$(RESET)\n"
	@printf "  $(GREEN)make local-up$(RESET)            Start local docker compose stack\n"
	@printf "  $(GREEN)make local-down$(RESET)          Stop local stack\n"
	@printf "  $(GREEN)make local-restart$(RESET)       Restart agent-helpdesk-01 locally\n"
	@printf "  $(GREEN)make local-build$(RESET)         docker compose build\n"
	@printf "  $(GREEN)make local-rebuild$(RESET)       docker compose build --no-cache\n"
	@printf "  $(GREEN)make local-status$(RESET)        docker compose ps (local)\n"
	@printf "  $(GREEN)make local-logs$(RESET)          Follow agent logs (local)\n"
	@printf "\n$(BOLD)SERVICENOW TESTING$(RESET)\n"
	@printf "  $(GREEN)make seed-tickets$(RESET)        Create the seed tickets in ServiceNow (SNOW_INSTANCE, SNOW_GROUP, SHARE_HOST)\n"
	@printf "  $(GREEN)make seed-verify$(RESET)         Report what the agent did with the latest seed run (PORTAL_CA, PORTAL_USER)\n"
	@printf "  $(GREEN)make seed-cleanup$(RESET)        Cancel the latest seed run's tickets (RUN=<id> for another run)\n"
	@printf "\n$(BOLD)CLEANUP$(RESET)\n"
	@printf "  $(GREEN)make clean$(RESET)               Remove local build/artifacts/\n"
	@printf "  $(GREEN)make clean-remote$(RESET)        Remove tarballs from /opt/praxova on remote\n"
	@printf "\n$(BOLD)VARIABLES$(RESET)  (override on command line)\n"
	@printf "  TAG=$(TAG)\n"
	@printf "  HOST=$(HOST)\n"
	@printf "  ENV_FILE=$(ENV_FILE)\n"
	@printf "  LLM_MODEL_URL=$(LLM_MODEL_URL)   LLM_MODEL_PATH=$(LLM_MODEL_PATH)   LLM_MODEL_SHA256=$(LLM_MODEL_SHA256)\n"

# =============================================================================
# Environment management
# =============================================================================
.PHONY: env-init
env-init:
	@printf "$(CYAN)-- Initialising .env --$(RESET)\n"
	@if [ -f "$(ENV_FILE)" ]; then \
		printf "$(YELLOW)WARNING: .env already exists -- not overwriting.\n  Delete it first if you want a fresh copy.$(RESET)\n"; \
	elif [ ! -f "$(ENV_EXAMPLE)" ]; then \
		printf "$(RED)ERROR: .env.example not found at $(ENV_EXAMPLE)\n  Commit a .env.example to the repo first.$(RESET)\n"; \
		exit 1; \
	else \
		cp $(ENV_EXAMPLE) $(ENV_FILE); \
		printf "$(GREEN)OK: .env created from .env.example\n  Fill in real values before running make deploy.$(RESET)\n"; \
	fi

.PHONY: env-check
env-check:
	@printf "$(CYAN)-- Validating .env --$(RESET)\n"
	@if [ ! -f "$(ENV_FILE)" ]; then \
		printf "$(RED)ERROR: .env not found -- run: make env-init$(RESET)\n"; \
		exit 1; \
	fi; \
	MISSING=""; \
	for KEY in $(REQUIRED_ENV_KEYS); do \
		VALUE=$$(grep -E "^$${KEY}=" "$(ENV_FILE)" | cut -d= -f2- | tr -d '"' | tr -d "'"); \
		if [ -z "$$VALUE" ] || echo "$$VALUE" | grep -qi "changeme"; then \
			MISSING="$$MISSING $$KEY"; \
		fi; \
	done; \
	if [ -n "$$MISSING" ]; then \
		printf "$(RED)ERROR: Missing or placeholder values in .env:$(RESET)\n"; \
		for K in $$MISSING; do printf "    - $$K\n"; done; \
		exit 1; \
	fi; \
	printf "$(GREEN)OK: .env looks good$(RESET)\n"

# =============================================================================
# Build targets
# =============================================================================
.PHONY: build
build:
	@printf "\n$(BOLD)$(CYAN)-- Building container images TAG=$(TAG) --$(RESET)\n"
	@mkdir -p $(ARTIFACTS_DIR)
	$(SCRIPTS_DIR)/build-containers.sh $(TAG)
	@printf "$(GREEN)OK: Build complete -- artifacts in build/artifacts/$(RESET)\n"

.PHONY: build-skip-llm
build-skip-llm:
	@printf "\n$(BOLD)$(CYAN)-- Building images (skipping LLM server) --$(RESET)\n"
	@mkdir -p $(ARTIFACTS_DIR)
	$(SCRIPTS_DIR)/build-containers.sh --skip-llm $(TAG)
	@printf "$(GREEN)OK: Build complete$(RESET)\n"

.PHONY: build-toolserver build-toolserver-msi
build-toolserver:
	@printf "\n$(BOLD)$(CYAN)-- Building tool server on Windows build VM --$(RESET)\n"
	$(SCRIPTS_DIR)/build-toolserver.sh
	@printf "$(GREEN)OK: Tool server build complete$(RESET)\n"

build-toolserver-msi:
	@printf "\n$(BOLD)$(CYAN)-- Building tool server + MSI + Setup EXE on Windows build VM --$(RESET)\n"
	$(SCRIPTS_DIR)/build-toolserver.sh --msi
	@printf "$(GREEN)OK: Tool server + MSI + Setup EXE build complete$(RESET)\n"

.PHONY: build-all
build-all: build build-toolserver
	@printf "\n$(BOLD)$(GREEN)OK: All builds complete (containers + tool server)$(RESET)\n"

# =============================================================================
# Internal pre-deploy guard (not meant to be called directly)
# =============================================================================
.PHONY: _pre-deploy
_pre-deploy: env-check ping

# deploy-containers.sh exits 3 when the stack started but the portal health
# check timed out (warn and continue); any other non-zero exit is a failed
# deploy (the stack may be down), which stops make.
DEPLOY_RC_CHECK = rc=$$?; \
	if [ $$rc -eq 3 ]; then printf "$(YELLOW)WARNING: the stack started but the portal health check timed out. Run: make status$(RESET)\n"; \
	elif [ $$rc -ne 0 ]; then printf "$(RED)ERROR: deploy-containers.sh failed (exit $$rc); the stack may be down. Run: make status$(RESET)\n"; exit $$rc; fi

# =============================================================================
# Deploy targets
# =============================================================================
.PHONY: deploy
deploy: build _pre-deploy
	@printf "\n$(BOLD)$(CYAN)-- Deploying TAG=$(TAG) to $(HOST) --$(RESET)\n"
	$(SCRIPTS_DIR)/deploy-containers.sh $(HOST) $(TAG) $(ENV_FILE); \
		$(DEPLOY_RC_CHECK)
	@printf "$(GREEN)OK: Deploy step complete$(RESET)\n"

.PHONY: deploy-only
deploy-only: _pre-deploy
	@printf "\n$(BOLD)$(CYAN)-- Deploying existing tarballs TAG=$(TAG) --$(RESET)\n"
	$(SCRIPTS_DIR)/deploy-containers.sh $(HOST) $(TAG) $(ENV_FILE); \
		$(DEPLOY_RC_CHECK)
	@printf "$(GREEN)OK: Deploy step complete$(RESET)\n"

.PHONY: deploy-skip-llm
deploy-skip-llm: _pre-deploy
	@printf "\n$(BOLD)$(CYAN)-- Deploying (skipping LLM server reload) --$(RESET)\n"
	$(SCRIPTS_DIR)/deploy-containers.sh --skip-llm $(HOST) $(TAG) $(ENV_FILE); \
		$(DEPLOY_RC_CHECK)
	@printf "$(GREEN)OK: Deploy step complete$(RESET)\n"

# =============================================================================
# Full from-scratch sequence
# =============================================================================
.PHONY: full
full: build _pre-deploy
	@printf "\n$(BOLD)$(CYAN)-- Full from-scratch deploy TAG=$(TAG) --$(RESET)\n"
	$(SCRIPTS_DIR)/deploy-containers.sh $(HOST) $(TAG) $(ENV_FILE); \
		$(DEPLOY_RC_CHECK)
	$(MAKE) pull-model
	@printf "\n$(BOLD)$(GREEN)OK: Full deploy complete$(RESET)\n"
	@printf "  Portal:  https://$(HOST_IP):5001\n"
	@printf "  API:     https://$(HOST_IP):5000/api/health/\n"
	@printf "\n  Next steps:\n"
	@printf "    1. Visit portal, API Keys, New Key, Role Agent\n"
	@printf "    2. Add PRAXOVA_API_KEY to .env\n"
	@printf "    3. Run: make deploy-skip-llm\n"

# =============================================================================
# Model management
# =============================================================================
.PHONY: pull-model
pull-model:
	@if [ -n "$(LLM_MODEL_URL)" ] && [ -n "$(LLM_MODEL_PATH)" ]; then \
		printf "$(RED)ERROR: set exactly one of LLM_MODEL_URL or LLM_MODEL_PATH, not both.$(RESET)\n"; exit 1; \
	fi
	@if [ -z "$(LLM_MODEL_URL)" ] && [ -z "$(LLM_MODEL_PATH)" ]; then \
		printf "$(RED)ERROR: set LLM_MODEL_URL or LLM_MODEL_PATH.$(RESET)\n"; \
		printf "Usage: make pull-model LLM_MODEL_URL=https://huggingface.co/.../model-Q4_K_M.gguf\n"; \
		printf "   or: make pull-model LLM_MODEL_PATH=~/models/model-Q4_K_M.gguf   (copied from this machine)\n"; \
		printf "Optional: LLM_MODEL_SHA256=<hex> verifies the file.\n"; \
		exit 1; \
	fi
	@if [ -n "$(LLM_MODEL_PATH)" ] && [ ! -f "$(LLM_MODEL_PATH)" ]; then \
		printf "$(RED)ERROR: LLM_MODEL_PATH not found: $(LLM_MODEL_PATH)$(RESET)\n"; exit 1; \
	fi
	@printf "\n$(BOLD)$(CYAN)-- Provisioning GGUF model into the LLM server volume on $(HOST) --$(RESET)\n"
	@if [ -n "$(LLM_MODEL_PATH)" ]; then \
		ssh $(HOST) "mkdir -p /var/tmp/praxova-model" && \
		rsync --partial --progress -e ssh "$(LLM_MODEL_PATH)" $(HOST):/var/tmp/praxova-model/model.gguf && \
		ssh $(HOST) "MODEL_STAGED=/var/tmp/praxova-model/model.gguf MODEL_SHA256='$(LLM_MODEL_SHA256)' STACK_DIR=/opt/praxova bash -s" < $(SCRIPTS_DIR)/provision-model.sh && \
		ssh $(HOST) "rm -rf /var/tmp/praxova-model"; \
	else \
		ssh $(HOST) "MODEL_URL='$(LLM_MODEL_URL)' MODEL_SHA256='$(LLM_MODEL_SHA256)' STACK_DIR=/opt/praxova bash -s" < $(SCRIPTS_DIR)/provision-model.sh; \
	fi
	@printf "$(GREEN)OK: Model provisioned. Restart the LLM server: ssh $(HOST) 'cd /opt/praxova && docker compose restart llm'$(RESET)\n"

# =============================================================================
# Infra / status checks
# =============================================================================
.PHONY: ping
ping:
	@printf "$(CYAN)Checking SSH connectivity to $(HOST)$(RESET)\n"
	@ssh-keygen -R $(HOST_IP) > /dev/null 2>&1 || true
	@ssh-keyscan -H $(HOST_IP) >> ~/.ssh/known_hosts 2>/dev/null
	@ssh -o ConnectTimeout=5 -o BatchMode=yes $(HOST) "echo ok" > /dev/null 2>&1 || { \
		printf "$(RED)ERROR: Cannot reach $(HOST) -- is the VM up and SSH key loaded?$(RESET)\n"; \
		exit 1; \
	}
	@printf "$(GREEN)OK: $(HOST) reachable$(RESET)\n"

.PHONY: verify-gpu
verify-gpu:
	@printf "\n$(BOLD)$(CYAN)-- GPU passthrough verification on $(HOST) --$(RESET)\n"
	@printf "$(CYAN)nvidia-smi:$(RESET)\n"
	ssh $(HOST) "nvidia-smi"
	@printf "\n$(CYAN)CUDA container test:$(RESET)\n"
	ssh $(HOST) "docker run --rm --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi"
	@printf "$(GREEN)OK: Expect Titan Xp 12GB / CUDA 12.4 / Driver 580+$(RESET)\n"

.PHONY: status
status:
	@printf "\n$(BOLD)$(CYAN)-- Stack status on $(HOST) --$(RESET)\n"
	ssh $(HOST) "cd /opt/praxova && docker compose ps"

.PHONY: logs
logs:
	ssh $(HOST) "cd /opt/praxova && docker compose logs --tail=50"

.PHONY: logs-portal
logs-portal:
	ssh $(HOST) "cd /opt/praxova && docker compose logs --tail=100 admin-portal"

.PHONY: logs-agent
logs-agent:
	ssh $(HOST) "cd /opt/praxova && docker compose logs --tail=100 agent-helpdesk-01"

# =============================================================================
# Cleanup
# =============================================================================
.PHONY: clean
clean:
	@printf "\n$(BOLD)$(CYAN)-- Cleaning local build artifacts --$(RESET)\n"
	rm -rf $(ARTIFACTS_DIR)
	@printf "$(GREEN)OK: build/artifacts/ removed$(RESET)\n"

.PHONY: clean-remote
clean-remote:
	@printf "\n$(BOLD)$(CYAN)-- Removing tarballs on $(HOST) --$(RESET)\n"
	ssh $(HOST) "rm -f /opt/praxova/*.tar"
	@printf "$(GREEN)OK: Remote tarballs removed$(RESET)\n"

# =============================================================================
# Local docker compose (workstation stack)
# These operate on the local docker compose stack, not VM 110.
# =============================================================================
.PHONY: local-up local-down local-restart local-build local-rebuild local-status local-logs

local-up:
	@printf "\n$(BOLD)$(CYAN)-- Starting local stack --$(RESET)\n"
	docker compose up -d
	@printf "$(GREEN)OK: Local stack started$(RESET)\n"

local-down:
	@printf "\n$(BOLD)$(CYAN)-- Stopping local stack --$(RESET)\n"
	docker compose down
	@printf "$(GREEN)OK: Local stack stopped$(RESET)\n"

local-restart:
	@printf "\n$(BOLD)$(CYAN)-- Restarting agent-helpdesk-01 --$(RESET)\n"
	docker compose restart agent-helpdesk-01
	@printf "$(GREEN)OK: Agent restarted$(RESET)\n"

local-build:
	@printf "\n$(BOLD)$(CYAN)-- Building local images (docker compose) --$(RESET)\n"
	docker compose build
	@printf "$(GREEN)OK: Local build complete$(RESET)\n"

local-rebuild:
	@printf "\n$(BOLD)$(CYAN)-- Rebuilding local images (no cache) --$(RESET)\n"
	docker compose build --no-cache
	@printf "$(GREEN)OK: Local rebuild complete$(RESET)\n"

local-status:
	docker compose ps

local-logs:
	docker compose logs -f agent-helpdesk-01

# =============================================================================
# Seed tickets: fixed ServiceNow incidents for regression tests (env-setup/seed-tickets)
# Passwords are prompted for. Example:
#   make seed-tickets SNOW_INSTANCE=https://dev12345.service-now.com SNOW_GROUP="Help Desk" \
#        SHARE_HOST=dc01.montanifarms.com
# =============================================================================
.PHONY: seed-tickets seed-verify seed-cleanup

SEED_TOOL   := .venv/bin/python env-setup/seed-tickets/seed_tickets.py
SNOW_USER   ?= praxova-integration
PORTAL_URL  ?= https://$(lastword $(subst @, ,$(HOST))):5001

seed-tickets:
	@test -n "$(SNOW_INSTANCE)" -a -n "$(SNOW_GROUP)" -a -n "$(SHARE_HOST)" || \
		{ printf "Set SNOW_INSTANCE, SNOW_GROUP and SHARE_HOST (see env-setup/seed-tickets/README.md)\n"; exit 1; }
	$(SEED_TOOL) seed --instance "$(SNOW_INSTANCE)" --username "$(SNOW_USER)" \
		--group "$(SNOW_GROUP)" --share-host "$(SHARE_HOST)" $(if $(CASES),--cases "$(CASES)")

seed-verify:
	$(SEED_TOOL) verify --username "$(SNOW_USER)" $(if $(RUN),--run "$(RUN)") \
		$(if $(PORTAL_CA),--portal-url "$(PORTAL_URL)" --portal-ca "$(PORTAL_CA)" --portal-username "$(PORTAL_USER)")

seed-cleanup:
	$(SEED_TOOL) cleanup --username "$(SNOW_USER)" $(if $(RUN),--run "$(RUN)")

# =============================================================================
# Convenience: build + deploy, skip LLM server (most common daily workflow)
# =============================================================================
.PHONY: ship

ship: build-skip-llm deploy-skip-llm
	@printf "\n$(BOLD)$(GREEN)OK: Build + deploy complete (LLM server unchanged)$(RESET)\n"
