# Golden Path PoC: one command to start, verify and tear down the whole local stack.
#   make up     -> cluster + Floci (AWS) + Terraform + observability + apps + smoke and IAM tests
#   make down   -> removes everything `make up` created
#   make help   -> every target
# Each step is idempotent: `make up` can be re-run after a failure.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

PROFILE ?= golden-path-eks
CPUS    ?= 6
MEMORY  ?= 8g

# Sample services: <release>:<namespace>:<secrets>. The producer comes first.
# Each one gets only the Secrets it uses (see infra/terraform/create-k8s-secrets.sh).
SERVICES := orders-service:orders:rds-iam,msk \
            shipping-service:shipping:msk

COMPOSE     := docker compose -f infra/floci/compose.yaml
TF          := terraform -chdir=infra/terraform
TOOLS       := docker minikube kubectl helm terraform curl jq

.PHONY: help iam-test up down tools cluster aws observability app smoke test slo-drill

help: ## Show this help
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-14s %s\n", $$1, $$2}'

up: tools cluster aws observability app smoke iam-test ## Start everything and run the smoke test
	@echo
	@echo "Golden path is up. Grafana: kubectl -n observability port-forward svc/grafana 3000:80  (admin/admin)"

tools: ## Check that the required tools are installed
	@missing=0; for t in $(TOOLS); do \
	  command -v $$t >/dev/null || { echo "missing: $$t (see README, Prerequisites)"; missing=1; }; \
	done; \
	docker compose version >/dev/null 2>&1 || { echo "missing: docker compose plugin"; missing=1; }; \
	exit $$missing

cluster: ## 1. Start the minikube cluster
	@# `minikube start` on a running cluster restarts every pod: skip it when already up.
	@if minikube status -p $(PROFILE) >/dev/null 2>&1; then \
	  echo "minikube profile $(PROFILE) already running"; \
	  kubectl config use-context $(PROFILE); \
	else \
	  minikube start -p $(PROFILE) --cpus $(CPUS) --memory $(MEMORY); \
	fi

aws: ## 2-3. Start Floci and create MSK, RDS and IAM roles
	$(COMPOSE) up -d --wait
	$(TF) init -input=false
	$(TF) apply -input=false -auto-approve

observability: ## 4. Install the observability stack and wait until it is ready
	@# The lag collector reads the broker address from its Secret.
	./infra/terraform/create-k8s-secrets.sh kafka-lag-collector observability msk
	./platform/observability/install.sh
	kubectl -n observability rollout status deploy --timeout=600s
	kubectl -n observability rollout status statefulset --timeout=600s
	kubectl -n observability wait --for=condition=Ready pod --all --timeout=600s

app: ## 5-6. Build the sample apps, create their Secrets and deploy them
	@# The image comes from each values file, so the tag lives in one place only.
	@for svc in $(SERVICES); do \
	  IFS=: read -r release ns secrets <<<"$$svc"; \
	  values=charts/java-service/examples/$$release-local.yaml; \
	  repo=$$(sed -n 's/^  repository: *\([^ #]*\).*/\1/p' $$values); \
	  tag=$$(sed -n 's/^  tag: *"\{0,1\}\([^" #]*\)"\{0,1\}.*/\1/p' $$values); \
	  echo "==> $$release ($$repo:$$tag) in namespace $$ns"; \
	  minikube -p $(PROFILE) image build -t $$repo:$$tag examples/$$release; \
	  ./infra/terraform/create-k8s-secrets.sh $$release $$ns $$secrets; \
	  helm upgrade --install $$release charts/java-service -n $$ns -f $$values; \
	done

smoke: ## 7. End-to-end check (both apps, Tempo, Prometheus, Loki)
	./scripts/smoke-test.sh

iam-test: ## Check that IAM is enforced locally (policies and RDS login)
	./scripts/test-iam.sh

test: ## Static tests (what CI runs): chart, Terraform, SLO rules
	./scripts/test-chart.sh
	$(TF) init -input=false -backend=false >/dev/null
	$(TF) test
	python3 platform/observability/slo/generate.py --check
	docker run --rm -v "$(CURDIR)/platform/observability/slo:/slo:Z" --entrypoint promtool \
	  prom/prometheus:v3.16.0 test rules /slo/rules.test.yaml

slo-drill: ## Cause a real incident (MODE=http, event or lag) and check that it pages
	./scripts/slo-drill.sh $(or $(MODE),http)

down: ## Delete the cluster, the emulator and the Terraform state
	-minikube delete -p $(PROFILE)
	@# Containers Floci started (PostgreSQL, Redpanda) live on its network.
	docker ps -aq --filter network=golden-path-eks | xargs -r docker rm -f -v
	-$(COMPOSE) down
	@# Their data volumes, only those named in THIS project's Terraform state: other
	@# Floci projects on this machine are left alone.
	@ids=$$(grep -ohE 'floci-aws-msk-[0-9a-f]+|db-[0-9A-F]{24}' infra/terraform/terraform.tfstate* 2>/dev/null | sort -u | paste -sd'|' || true); \
	if [ -n "$$ids" ]; then docker volume ls -q | grep -E "$$ids" | xargs -r docker volume rm || true; fi
	rm -f infra/terraform/terraform.tfstate*
