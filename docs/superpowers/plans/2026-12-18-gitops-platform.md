# Declarative GitOps & Progressive Delivery Platform Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a complete, reproducible GitOps & Progressive Delivery platform on local `kind` using Terraform, Calico, ArgoCD + SOPS/KSOPS, Istio Gateway API, Argo Rollouts, and Prometheus auto-rollback.

**Architecture:** Terraform (`terraform/`) provisions Layer-0 infrastructure (`kind` multi-node cluster, Calico CNI, `sops-age` secret, ArgoCD with KSOPS, and root `Application`). ArgoCD (`infra/`) continuously reconciles Gateway API CRDs, Istio, Argo Rollouts + Gateway API plugin, Prometheus, and Kustomize-overlaid `dev`/`prod` workloads (`workloads/`).

**Tech Stack:** Terraform (`tehcyx/kind ~> 0.13.0`, `hashicorp/helm ~> 3.3.0`, `hashicorp/kubernetes ~> 3.6.0`), Python 3.12 (stdlib `http.server`), `kind`, Calico, ArgoCD + KSOPS, Mozilla SOPS + `age`, Istio + Kubernetes Gateway API, Argo Rollouts, Prometheus.

**Spec:** [2026-12-18-gitops-platform-design.md](file:///home/jithin/Desktop/Projects/ibss-platform/docs/superpowers/specs/2026-12-18-gitops-platform-design.md)

## Global Constraints
- Zero plaintext Kubernetes `Secret` manifests committed in Git; all secrets encrypted via SOPS + `age`.
- No long-lived environment Git branches; use Kustomize directory overlays (`workloads/overlays/dev`, `workloads/overlays/prod`).
- Explicit container `requests` and `limits` + non-root `securityContext` on all application pods.
- Real `NetworkPolicy` enforcement via Calico CNI (`disable_default_cni = true`).
- ArgoCD applications configured with `automated: { selfHeal: true, prune: true }`.

## Review Focus
- `sops-age` key mismatch between local `~/.config/sops/age/keys.txt` and committed `secret.enc.yaml` -> test `sops -d` in Task 4.
- `argocd-repo-server` KSOPS plugin permissions / missing `--enable-alpha-plugins --enable-exec` -> verify `kustomize build --enable-alpha-plugins --enable-exec` in Task 4.
- Istio Gateway Service NodePort mismatch vs `kind` `extra_port_mappings` (`30080`/`30443`) -> pin NodePorts explicitly in `infra/istio/` and `terraform/kind.tf`.
- `NetworkPolicy` blocking Prometheus scrape or Istio Gateway traffic -> explicitly allow ingress from `istio-system` and `monitoring` namespaces in Task 4.
- Prometheus `AnalysisTemplate` divide-by-zero when zero requests hit canary -> guard PromQL with `or vector(0)` in Task 4.

---

### Task 1: Demo Python Application & Dockerfile

**Files:**
- Create: `app/server.py`
- Create: `app/test_server.py`
- Create: `app/Dockerfile`

**Interfaces:**
- Produces: HTTP server on `:8080` exposing `GET /` (JSON `{version, env, secret_checksum, pod}`), `GET /healthz` (`200`), `GET /metrics` (Prometheus `http_requests_total{status=...}`), `GET /error` (`500`), controlled by env vars `APP_VERSION`, `APP_ENV`, `APP_SECRET`, `SIMULATE_ERROR_RATE`.

- [ ] **Step 1: Write failing unit tests in `app/test_server.py`**
Test `GET /` returns `200` with JSON containing `version`, `env`, `secret_checksum` (SHA-256 prefix, never raw `APP_SECRET`), `GET /healthz` returns `200`, `GET /error` returns `500`, and `GET /metrics` contains `http_requests_total{status="200"}` and `http_requests_total{status="500"}`.

- [ ] **Step 2: Run tests to verify failure**
Run: `cd app && python3 -m unittest test_server.py -v`
Expected: FAIL (missing `server.py`).

- [ ] **Step 3: Implement `app/server.py`**
Stdlib-only Python 3.12 `http.server.ThreadingHTTPServer` (`hashlib.sha256`, `threading.Lock`, `random`). Hash `APP_SECRET` to 12-char hex `secret_checksum`. Increment thread-safe 2xx/5xx counters and expose Prometheus text format at `/metrics`.

- [ ] **Step 4: Run tests to verify pass**
Run: `cd app && python3 -m unittest test_server.py -v`
Expected: PASS.

- [ ] **Step 5: Create non-root `app/Dockerfile` and verify build**
Build `python:3.12-alpine` image with non-root user and `ARG APP_VERSION=v1`.
Run: `docker build --build-arg APP_VERSION=v1 -t demo-app:v1 app/`
Expected: Exit 0.

- [ ] **Step 6: Commit**
`git add app/ && git commit -m "feat(app): add Python demo HTTP server with metrics and non-root Dockerfile"`

---

### Task 2: Layer-0 Terraform IaC (`terraform/`)

**Files:**
- Create: `terraform/versions.tf`
- Create: `terraform/variables.tf`
- Create: `terraform/providers.tf`
- Create: `terraform/kind.tf`
- Create: `terraform/calico.tf`
- Create: `terraform/argocd.tf`

**Interfaces:**
- Consumes: `var.cluster_name` (`gitops-platform`), `var.repo_url`, `var.target_revision` (`main`), `var.sops_age_key_file` (`~/.config/sops/age/keys.txt`).
- Produces: Running `kind` cluster (`1` control-plane + `2` workers, ports `80->30080`, `443->30443`), Calico CNI, `argocd` namespace with `Secret/sops-age`, ArgoCD Helm release with KSOPS init-container + `--enable-alpha-plugins --enable-exec`, and root `Application` pointing to `infra/argocd-apps`.

- [ ] **Step 1: Write `terraform/versions.tf`, `terraform/variables.tf`, `terraform/providers.tf`**
Pin `tehcyx/kind ~> 0.13.0`, `hashicorp/helm ~> 3.3.0`, `hashicorp/kubernetes ~> 3.6.0`. Wire `helm` and `kubernetes` provider auth from `kind_cluster.this` outputs.

- [ ] **Step 2: Write `terraform/kind.tf`**
Define `kind_cluster.this` with `disable_default_cni = true`, `pod_subnet = "192.168.0.0/16"`, 1 `control-plane` (with `extra_port_mappings` `80->30080`, `443->30443`), and 2 `worker` nodes.

- [ ] **Step 3: Write `terraform/calico.tf`**
Install `tigera-operator` Helm chart in `tigera-operator` namespace (`depends_on = [kind_cluster.this]`).

- [ ] **Step 4: Write `terraform/argocd.tf`**
Create `kubernetes_namespace.argocd`, `kubernetes_secret.sops_age` (reading `file(pathexpand(var.sops_age_key_file))`), `helm_release.argocd` (configuring `repoServer` KSOPS init-container + `SOPS_AGE_KEY_FILE` env + `kustomize.buildOptions: --enable-alpha-plugins --enable-exec`), and `kubernetes_manifest.root_app` applying the App-of-Apps `Application`.

- [ ] **Step 5: Validate Terraform syntax**
Run: `cd terraform && terraform init -backend=false && terraform validate`
Expected: `Success! The configuration is valid.`

- [ ] **Step 6: Commit**
`git add terraform/ && git commit -m "feat(terraform): add kind, Calico, ArgoCD+KSOPS, and root app IaC"`

---

### Task 3: GitOps Infrastructure Applications (`infra/`)

**Files:**
- Create: `infra/argocd-apps/kustomization.yaml`
- Create: `infra/argocd-apps/gateway-api.yaml`
- Create: `infra/argocd-apps/istio.yaml`
- Create: `infra/argocd-apps/argo-rollouts.yaml`
- Create: `infra/argocd-apps/monitoring.yaml`
- Create: `infra/argocd-apps/demo-app-dev.yaml`
- Create: `infra/argocd-apps/demo-app-prod.yaml`
- Create: `infra/gateway-api/kustomization.yaml`
- Create: `infra/istio/kustomization.yaml` + GatewayClass / Gateway Service NodePort config
- Create: `infra/argo-rollouts/kustomization.yaml` + `argo-rollouts-config.yaml` (Gateway API plugin)
- Create: `infra/monitoring/kustomization.yaml` + `prometheus.yaml` (RBAC, ConfigMap, Deployment, Service)

**Interfaces:**
- Produces: ArgoCD `Application` sync-waves (`0`: `gateway-api` + `istio`; `1`: `argo-rollouts` + `monitoring`; `2`: `demo-app-dev` + `demo-app-prod`), all with `automated: { selfHeal: true, prune: true }`. Prometheus Service at `http://prometheus.monitoring.svc.cluster.local:9090`.

- [ ] **Step 1: Create `infra/argocd-apps/` Application manifests with sync-waves**
- [ ] **Step 2: Create `infra/gateway-api/kustomization.yaml` and `infra/istio/` manifests**
Configure Istio `base` + `istiod` + Gateway API `GatewayClass` (`istio`) and ensure Gateway Service uses NodePorts `30080`/`30443`.
- [ ] **Step 3: Create `infra/argo-rollouts/` manifests**
Install Argo Rollouts + `argo-rollouts-config` ConfigMap registering `argoproj-labs/gatewayAPI` plugin binary.
- [ ] **Step 4: Create `infra/monitoring/` lightweight Prometheus manifests**
Scrape `demo-app` pods with `prometheus.io/scrape: "true"` annotation in `dev` and `prod` namespaces.
- [ ] **Step 5: Validate all `infra/` Kustomize builds**
Run: `for d in infra/argocd-apps infra/argo-rollouts infra/monitoring; do kubectl kustomize "$d" > /dev/null; done`
Expected: Exit 0 with zero errors.
- [ ] **Step 6: Commit**
`git add infra/ && git commit -m "feat(infra): add ArgoCD app-of-apps for Gateway API, Istio, Rollouts, and Prometheus"`

---

### Task 4: Workloads, SOPS Secrets & Progressive Delivery (`workloads/`)

**Files:**
- Create: `.sops.yaml`
- Create: `workloads/base/kustomization.yaml`
- Create: `workloads/base/ksops-generator.yaml`
- Create: `workloads/base/secret.enc.yaml`
- Create: `workloads/base/rollout.yaml`
- Create: `workloads/base/service.yaml`
- Create: `workloads/base/gateway-route.yaml`
- Create: `workloads/base/networkpolicy.yaml`
- Create: `workloads/base/analysis-template.yaml`
- Create: `workloads/overlays/dev/kustomization.yaml` (+ patch)
- Create: `workloads/overlays/prod/kustomization.yaml` (+ canary/replica patch)

**Interfaces:**
- Consumes: `GatewayClass/istio`, `argo-rollouts` Gateway API plugin, `http://prometheus.monitoring.svc.cluster.local:9090`.
- Produces: `dev` and `prod` `Rollout`s, `Gateway` + `HTTPRoute` (`dev.demo.local`, `prod.demo.local`), SOPS-encrypted `Secret`, `NetworkPolicy`, `AnalysisTemplate` (`error-rate` failing when 5xx ratio > `0.05`).

- [ ] **Step 1: Generate local `age` key if missing, create `.sops.yaml`, encrypt `workloads/base/secret.enc.yaml`**
- [ ] **Step 2: Create `workloads/base/` manifests (`rollout.yaml`, `service.yaml`, `gateway-route.yaml`, `networkpolicy.yaml`, `analysis-template.yaml`, `ksops-generator.yaml`, `kustomization.yaml`)**
Ensure `AnalysisTemplate` uses `(sum(rate(http_requests_total{status=~"5..",app="demo-app",env="{{args.env}}"}[1m])) or vector(0)) / (sum(rate(http_requests_total{app="demo-app",env="{{args.env}}"}[1m])) or vector(1))` and fails when `result[0] > 0.05`.
- [ ] **Step 3: Create `workloads/overlays/dev/` and `workloads/overlays/prod/`**
- [ ] **Step 4: Verify SOPS decryption and Kustomize rendering**
Run: `sops -d workloads/base/secret.enc.yaml > /dev/null && kubectl kustomize workloads/overlays/prod --enable-alpha-plugins --enable-exec > /dev/null` (or verify without plaintext secrets in Git).
Expected: Exit 0.
- [ ] **Step 5: Commit**
`git add .sops.yaml workloads/ && git commit -m "feat(workloads): add SOPS secrets, Gateway API routes, Rollouts, and NetworkPolicies"`

---

### Task 5: Bootstrap Wrapper, CI & Documentation (`bootstrap.sh`, `README.md`)

**Files:**
- Create: `bootstrap.sh`
- Create: `.github/workflows/ci.yml`
- Create: `README.md`

**Interfaces:**
- Consumes: `terraform/`, `app/`, `infra/`, `workloads/`.
- Produces: Executable `./bootstrap.sh` that installs missing CLIs (`kind`, `sops`, `age`, `kubectl-argo-rollouts`), verifies `age` key, runs `terraform init && terraform apply`, builds/loads `demo-app:v1`, `demo-app:v2`, `demo-app:v2-bad` into `kind`, and prints ArgoCD admin password + demo URLs.

- [ ] **Step 1: Write `bootstrap.sh` (`chmod +x`)**
- [ ] **Step 2: Write `.github/workflows/ci.yml`** (Go tests, Terraform validate, Kustomize build check, optional GHCR image build)
- [ ] **Step 3: Write `README.md`**
Include Mermaid architecture diagram, "Why We Chose This" rationale table (Terraform+ArgoCD split, Calico over kindnet, SOPS+age over Sealed Secrets/Vault, Gateway API+Istio over Ingress, Kustomize overlays over Git branches), setup instructions, and 15-minute live demo runbook.
- [ ] **Step 4: Run end-to-end `./bootstrap.sh` verification on local machine**
Run: `./bootstrap.sh`
Verify: `kubectl get applications -n argocd` shows `Synced` & `Healthy`, `curl -H "Host: prod.demo.local" http://localhost/` returns `200` with `v1`, and `NetworkPolicy` + Prometheus `AnalysisTemplate` are active.
- [ ] **Step 5: Commit**
`git add bootstrap.sh .github/ README.md && git commit -m "feat: add bootstrap.sh, CI workflow, and architecture README"`
