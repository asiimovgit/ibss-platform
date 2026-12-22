.DEFAULT_GOAL := help

CLUSTER_NAME ?= gitops-platform
APP          ?= py-app
ENV          ?= prod
TAG          ?= v2
RATE         ?= 0.5
TF_STACK     := terraform/stacks/platform
TF_VARS      := ../../envs/local/terraform.tfvars
OVERLAY_FILE  = workloads/apps/$(APP)/values-$(ENV).yaml
SECRET_FILE   = workloads/apps/$(APP)/secrets/$(ENV)/secret.enc.yaml

define check_env
	@test -f "$(OVERLAY_FILE)" || { echo "ERROR: unknown APP='$(APP)' ENV='$(ENV)' (missing $(OVERLAY_FILE))"; exit 1; }
endef

.PHONY: help set-repo bootstrap build images init plan apply destroy \
        status sync ui argocd-pass prom-ui rollouts-ui rollout-watch logs events \
        promote fault \
        secret-edit secret-set secret-view secret-rotate \
        test validate fmt \
        demo-dev demo-prod demo-traffic demo-drift

help: ## Show available commands
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m [VAR=value]\n"} \
		/^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2 } \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)
	@echo

##@ Setup & Lifecycle
set-repo: ## Set GitHub repoURL across infra/argocd-apps (REPO_URL=...)
	@test -n "$(REPO_URL)" || { echo "ERROR: usage: make set-repo REPO_URL=https://github.com/<user>/ibss-platform.git"; exit 1; }
	@sed -i 's|https://github.com/[^/]*/ibss-platform.git|$(REPO_URL)|g' infra/argocd-apps/*.yaml
	@echo "Updated infra/argocd-apps/*.yaml -> $(REPO_URL)"

bootstrap: ## Full bootstrap via ./scripts/bootstrap.sh (CLIs, Terraform Layer-0, images, ArgoCD)
	./scripts/bootstrap.sh $(REPO_URL)

build: ## Build and load a single demo-app tag into kind (usage: make build TAG=v4)
	@docker info >/dev/null 2>&1 || { echo "ERROR: Docker daemon is not running."; exit 1; }
	@test -n "$(TAG)" || { echo "ERROR: usage: make build TAG=v4"; exit 1; }
	docker build --build-arg "APP_VERSION=$(TAG)" -t "demo-app:$(TAG)" app/
	@if ! kind load docker-image "demo-app:$(TAG)" --name "$(CLUSTER_NAME)" 2>/dev/null; then \
		echo "Importing demo-app:$(TAG) via ctr..."; \
		for node in $$(kind get nodes --name "$(CLUSTER_NAME)"); do \
			docker save "demo-app:$(TAG)" | docker exec -i "$$node" ctr --namespace=k8s.io images import - >/dev/null; \
		done; \
	fi

images: ## Rebuild and load demo-app:v1, v2, v3, v2-bad into kind cluster
	@docker info >/dev/null 2>&1 || { echo "ERROR: Docker daemon is not running."; exit 1; }
	@for tag in v1 v2 v3 v2-bad; do \
		echo "Building demo-app:$$tag..."; \
		docker build --build-arg "APP_VERSION=$$tag" -t "demo-app:$$tag" app/; \
		if ! kind load docker-image "demo-app:$$tag" --name "$(CLUSTER_NAME)" 2>/dev/null; then \
			echo "Importing demo-app:$$tag via ctr..."; \
			for node in $$(kind get nodes --name "$(CLUSTER_NAME)"); do \
				docker save "demo-app:$$tag" | docker exec -i "$$node" ctr --namespace=k8s.io images import - >/dev/null; \
			done; \
		fi; \
	done

init: ## Initialize Terraform stack providers and modules
	terraform -chdir=$(TF_STACK) init

plan: ## Preview Layer-0 Terraform changes using envs/local/terraform.tfvars
	terraform -chdir=$(TF_STACK) plan -var-file=$(TF_VARS)

apply: ## Apply Layer-0 Terraform changes using envs/local/terraform.tfvars
	terraform -chdir=$(TF_STACK) apply -var-file=$(TF_VARS)

destroy: ## Destroy kind cluster and clear local Terraform state (avoids ArgoCD finalizer hang)
	kind delete cluster --name "$(CLUSTER_NAME)"
	rm -f $(TF_STACK)/terraform.tfstate $(TF_STACK)/terraform.tfstate.backup $(TF_STACK)/*-config

##@ Observe & Debug
status: ## Show ArgoCD apps, Rollouts, and Istio Gateway status
	@kubectl get applications -n argocd || { echo "ERROR: cluster unreachable or ArgoCD not installed."; exit 1; }
	@kubectl get rollout -A 2>/dev/null || echo "(rollout CRD not installed yet — wait for argo-rollouts sync)"
	@kubectl get gateway -n istio-system 2>/dev/null || echo "(gateway CRD not installed yet — wait for gateway-api sync)"

sync: ## Force ArgoCD hard-refresh/reconcile (all apps, or NAME=<app>)
	@if [ -n "$(NAME)" ]; then \
		kubectl annotate application "$(NAME)" -n argocd argocd.argoproj.io/refresh=hard --overwrite; \
	else \
		apps=$$(kubectl get applications -n argocd -o jsonpath='{.items[*].metadata.name}') || exit 1; \
		for app in $$apps; do \
			kubectl annotate application "$$app" -n argocd argocd.argoproj.io/refresh=hard --overwrite; \
		done; \
	fi

argocd-pass: ## Print ArgoCD admin password
	@echo -n "admin / "
	@kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d && echo

ui: argocd-pass ## Print ArgoCD credentials and port-forward UI to http://localhost:8080
	@pkill -f "[p]ort-forward svc/argocd-server 8080:80" 2>/dev/null || true
	kubectl -n argocd port-forward svc/argocd-server 8080:80

prom-ui: ## Port-forward Prometheus UI to http://localhost:9090
	kubectl -n monitoring port-forward svc/prometheus 9090:9090

rollouts-ui: ## Open Argo Rollouts dashboard at http://localhost:3100
	kubectl argo rollouts dashboard -n $(ENV) --port 3100

rollout-watch: ## Watch Argo Rollout canary progression (ENV=prod|dev)
	$(check_env)
	kubectl argo rollouts get rollout $(APP) -n $(ENV) --watch

logs: ## Tail app pod logs (ENV=prod|dev)
	$(check_env)
	kubectl logs -n $(ENV) -l app=$(APP) --tail=50 -f

events: ## Show recent events for app namespace (ENV=prod|dev)
	$(check_env)
	kubectl get events -n $(ENV) --sort-by='.lastTimestamp' | tail -n 20

##@ Release & Fault Injection (Declarative GitOps)
promote: ## Bump image tag in env values (usage: make promote ENV=prod TAG=v2)
	$(check_env)
	@test -n "$(TAG)" || { echo "ERROR: TAG cannot be empty."; exit 1; }
	@sed -i 's|^tag:.*|tag: $(TAG)|' "$(OVERLAY_FILE)"
	@echo "Set $(ENV) image tag -> $(TAG) in $(OVERLAY_FILE). Commit & push to trigger Argo Rollouts."

fault: ## Set SIMULATE_ERROR_RATE in env values (usage: make fault ENV=prod RATE=0.5)
	$(check_env)
	@sed -i 's|^simulateErrorRate:.*|simulateErrorRate: "$(RATE)"|' "$(OVERLAY_FILE)"
	@echo "Set $(ENV) SIMULATE_ERROR_RATE -> $(RATE) in $(OVERLAY_FILE). Commit & push to trigger auto-rollback test."

##@ Secrets (SOPS + age, per-environment)
secret-edit: ## Open env SOPS secret in editor (ENV=dev|prod; handles unchanged exit 200)
	$(check_env)
	@test -f "$(SECRET_FILE)" || { echo "ERROR: missing $(SECRET_FILE)"; exit 1; }
	@sops "$(SECRET_FILE)"; rc=$$?; \
	if [ $$rc -eq 0 ]; then \
		echo "Updated $(SECRET_FILE) (encrypted)."; \
	elif [ $$rc -eq 200 ]; then \
		echo "No changes made to $(SECRET_FILE)."; \
	else \
		exit $$rc; \
	fi

secret-set: ## Set/update a secret key (ENV=dev|prod KEY=API_KEY VALUE=my-secret)
	$(check_env)
	@test -n "$(KEY)" -a -n "$(VALUE)" || { echo "ERROR: usage: make secret-set ENV=$(ENV) KEY=API_KEY VALUE=my-secret"; exit 1; }
	@sops --set '["stringData"]["$(KEY)"] "$(VALUE)"' "$(SECRET_FILE)"
	@echo "Updated $(KEY) in $(SECRET_FILE) (encrypted)."

secret-rotate: secret-set ## Set env secret key AND bump secretRev to force a restart (secret-set alone hot-reloads)
	@REV=$$(sed -n 's/^secretRev: *"\{0,1\}\([0-9]*\).*/\1/p' "$(OVERLAY_FILE)"); \
	test -n "$$REV" || { echo "ERROR: could not find secretRev in $(OVERLAY_FILE)"; exit 1; }; \
	NEXT=$$((REV + 1)); \
	sed -i "s|^secretRev:.*|secretRev: \"$$NEXT\"|" "$(OVERLAY_FILE)"; \
	echo "Bumped $(ENV) secret-rev $$REV -> $$NEXT. Commit & push to roll $(ENV) pods."

secret-view: ## Decrypt and display env SOPS secret locally (ENV=dev|prod)
	$(check_env)
	@sops -d "$(SECRET_FILE)"

##@ Test & Validate
fmt: ## Format Terraform files recursively
	terraform fmt -recursive terraform/

test: ## Run Python unit tests
	python3 -m unittest discover -s app -p "test_*.py" -v

validate: ## Validate Terraform, Helm chart, Kustomize, bash, and zero plaintext Secrets
	terraform -chdir=$(TF_STACK) validate
	helm lint workloads/charts/app
	@for d in infra/argocd-apps infra/istio infra/monitoring infra/tenants; do \
		kubectl kustomize "$$d" > /dev/null && echo "OK: $$d"; \
	done
	@! (grep -rn "^kind: Secret" workloads/ infra/ | grep -v "secret.enc.yaml") && echo "OK: zero plaintext Secrets"
	bash -n scripts/bootstrap.sh

##@ Live Demo Helpers
demo-dev: ## Curl dev endpoint via Istio Gateway
	@curl -sfS -H "Host: dev.demo.local" http://localhost/ && echo || { echo "ERROR: dev endpoint unreachable (check make status)."; exit 1; }

demo-prod: ## Curl prod endpoint via Istio Gateway
	@curl -sfS -H "Host: prod.demo.local" http://localhost/ && echo || { echo "ERROR: prod endpoint unreachable (check make status)."; exit 1; }

demo-traffic: ## Send 300 requests to prod in 2.5 minutes (for canary & bonus auto-rollback demo)
	@for i in $$(seq 1 300); do \
		printf "#%02d " "$$i"; \
		curl -sS -w " [http=%{http_code}]\n" -H "Host: prod.demo.local" http://localhost/ || echo " [http=err]"; \
		sleep 0.5; \
	done

demo-drift: ## Manually scale dev Rollout to 5 to trigger ArgoCD self-healing (prod replicas are HPA-owned)
	kubectl scale rollout $(APP) -n dev --replicas=5
	@echo "Scaled to 5. Watch ArgoCD revert to 1:"
	kubectl get rollout $(APP) -n dev --watch
