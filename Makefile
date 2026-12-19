.DEFAULT_GOAL := help

CLUSTER_NAME ?= gitops-platform
TF_STACK     := terraform/stacks/platform
TF_VARS      := ../../envs/local/terraform.tfvars

.PHONY: help set-repo bootstrap tf-plan tf-apply destroy status ui rollout-watch logs secret-edit secret-set secret-view test validate demo-dev demo-prod demo-traffic demo-drift

help: ## Show available commands
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} \
		/^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } \
		/^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)
	@echo

##@ Setup & Lifecycle
set-repo: ## Set GitHub repoURL across infra/argocd-apps (usage: make set-repo REPO_URL=https://github.com/user/repo.git)
	@test -n "$(REPO_URL)" || (echo "ERROR: pass REPO_URL=https://github.com/<user>/ibss-platform.git" && exit 1)
	@sed -i 's|https://github.com/YOUR_ORG/ibss-platform.git|$(REPO_URL)|g' infra/argocd-apps/*.yaml
	@echo "Updated infra/argocd-apps/*.yaml -> $(REPO_URL)"

bootstrap: ## Provision kind, Calico, ArgoCD+KSOPS, Istio, Rollouts, and demo workloads
	./bootstrap.sh $(REPO_URL)

tf-plan: ## Preview Layer-0 Terraform changes using envs/local/terraform.tfvars
	terraform -chdir=$(TF_STACK) plan -var-file=$(TF_VARS)

tf-apply: ## Apply Layer-0 Terraform changes using envs/local/terraform.tfvars
	terraform -chdir=$(TF_STACK) apply -var-file=$(TF_VARS)

destroy: ## Destroy kind cluster and Terraform-managed Layer-0 stack
	terraform -chdir=$(TF_STACK) destroy -auto-approve -var-file=$(TF_VARS)

##@ Observe & Debug
status: ## Show ArgoCD apps, Rollouts, and Istio Gateway status
	kubectl get applications -n argocd
	kubectl get rollout -A
	kubectl get gateway -n istio-system

ui: ## Print ArgoCD admin password and port-forward UI to http://localhost:8080
	@echo "Username: admin"
	@echo -n "Password: " && kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d && echo
	kubectl -n argocd port-forward svc/argocd-server 8080:80

rollout-watch: ## Watch prod Argo Rollout canary progression live
	kubectl argo rollouts get rollout demo-app -n prod --watch

logs: ## Tail prod demo-app pod logs
	kubectl logs -n prod -l app=demo-app --tail=50 -f

##@ Secrets (SOPS + age)
secret-edit: ## Open SOPS-encrypted secret in editor (auto re-encrypts on save)
	sops workloads/base/secret.enc.yaml

secret-set: ## Set/update a secret key (usage: make secret-set KEY=API_KEY VALUE=my-secret)
	@test -n "$(KEY)" -a -n "$(VALUE)" || (echo "ERROR: usage: make secret-set KEY=API_KEY VALUE=my-secret" && exit 1)
	sops --set '["stringData"]["$(KEY)"] "$(VALUE)"' workloads/base/secret.enc.yaml
	@echo "Updated $(KEY) in workloads/base/secret.enc.yaml (encrypted). Bump secret-rev in workloads/base/rollout.yaml and push."

secret-view: ## Decrypt and display SOPS secret locally (never commit output)
	sops -d workloads/base/secret.enc.yaml

##@ Test & Validate
test: ## Run Python unit tests
	python3 -m unittest discover -s app -p "test_*.py" -v

validate: ## Validate Terraform, Kustomize manifests, and confirm no plaintext Secrets in Git
	terraform -chdir=$(TF_STACK) validate
	@for d in infra/argocd-apps infra/istio infra/monitoring; do \
		kubectl kustomize "$$d" > /dev/null && echo "OK: $$d"; \
	done
	@! (grep -rn "kind: Secret" workloads/ infra/ | grep -v "secret.enc.yaml") && echo "OK: zero plaintext Secrets"
	bash -n bootstrap.sh

##@ Live Demo Helpers
demo-dev: ## Curl dev endpoint via Istio Gateway
	curl -sS -H "Host: dev.demo.local" http://localhost/ && echo

demo-prod: ## Curl prod endpoint via Istio Gateway
	curl -sS -H "Host: prod.demo.local" http://localhost/ && echo

demo-traffic: ## Send 60 requests to prod (for canary & bonus auto-rollback demo)
	@for i in $$(seq 1 60); do \
		printf "#%02d " "$$i"; \
		curl -sS -w " [http=%{http_code}]\n" -H "Host: prod.demo.local" http://localhost/; \
		sleep 0.5; \
	done

demo-drift: ## Manually scale prod Rollout to 5 to trigger ArgoCD self-healing
	kubectl scale rollout demo-app -n prod --replicas=5
	@echo "Scaled to 5. Watch ArgoCD revert to 2:"
	kubectl get rollout demo-app -n prod --watch
