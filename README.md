# GitOps & Progressive Delivery Platform (local Kubernetes)

This repo builds a small but complete Kubernetes platform on your laptop with **one command**.
Git is the only place where you change things. A tool inside the cluster (**Argo CD**) reads Git
and makes the cluster match it. New app versions go out slowly (a **canary** release), and if the
new version returns too many errors, it is **rolled back automatically**.

Built with **Terraform**, **kind + Calico**, **Argo CD + KSOPS (SOPS/age)**, **Istio + Kubernetes Gateway API**,
**Argo Rollouts** and **Prometheus**. Hard words are explained in the [glossary](#words-used-in-this-readme) at the end.

**What a reviewer can see in about 15 minutes:**

1. One command creates the cluster, the platform tools and two environments (`dev`, `prod`).
2. A new version is released to 20% of users first, checked, then to everyone.
3. A secret is changed in Git (encrypted) and the running app sees it **without a restart**.
4. A manual change in the cluster is undone by Argo CD within seconds.
5. A bad version is stopped and rolled back by a metric check, with no human action.

## How This Meets the Assignment

Each row is one requirement from the assignment, and where to find it in this repo.

| Requirement | How it is done | Where to look |
|---|---|---|
| Cluster and engine set up by one script or IaC | `make bootstrap` runs `scripts/bootstrap.sh`, which runs Terraform: kind cluster, Calico network, Argo CD, `root-app` | `scripts/bootstrap.sh`, `terraform/` |
| GitOps engine linked to this repo | Terraform creates `root-app`, which points Argo CD at `infra/argocd-apps/` on `main` (`make set-repo` for forks) | `terraform/envs/local/terraform.tfvars`, `infra/argocd-apps/` |
| Core tools, environment settings and app settings kept apart | Tools in `infra/`, one shared chart in `workloads/charts/app`, one values file per environment | `infra/`, `workloads/` |
| Folders/overlays instead of long-lived branches | Environments are `values-dev.yaml` / `values-prod.yaml` on one branch (`main`) | `workloads/apps/py-app/` |
| No plaintext secrets; SOPS / Sealed Secrets / ESO | SOPS + age, decrypted in memory by KSOPS inside Argo CD. CI fails on any plain Secret | `workloads/apps/py-app/secrets/`, `.github/workflows/ci.yml` |
| Demo app in simulated environments | Python server in `dev` and `prod` namespaces | `app/`, `infra/tenants/` |
| Canary or Blue/Green with an advanced controller and the router | Argo Rollouts canary; its Gateway API plugin changes the Istio `HTTPRoute` weights | `workloads/charts/app/templates/rollout.yaml`, `httproute.yaml` |
| Promotion only through code or metrics, no manual `kubectl` | `make promote` / `make fault` only edit Git files; the metric check decides go or rollback | [Promotion Flow](#promotion-flow-dev--prod), `Makefile` |
| Drift detection and self-healing | Argo CD checks Git every 15s with `selfHeal: true`; `make demo-drift` shows it | `infra/argocd/values.yaml`, demo step 4 |
| Requests/limits and network policies | Requests/limits in the chart + `LimitRange`; `default-deny` + one allow rule per app | `workloads/charts/app/values.yaml`, `infra/tenants/namespaces.yaml`, `networkpolicy.yaml` |
| README explaining architecture and flow | This file: [How it works](#how-it-works-in-6-steps), diagrams, [Why We Built It This Way](#why-we-built-it-this-way) | `README.md` |
| 15-minute demo: version update, secret rotation, drift | Runbook steps 2, 3 and 4 | [Live Demo Runbook](#15-minute-live-demo-runbook) |
| Bonus: automatic rollback on errors | `AnalysisTemplate` asks Prometheus for the 5xx ratio; above 5% the canary is aborted | `workloads/charts/app/templates/analysis-template.yaml`, demo step 5 |

## How it works (in 6 steps)

1. **Terraform** (run once from your laptop) creates the `kind` cluster, installs the Calico network and Argo CD,
   and creates one starting Application called `root-app`. After that, Terraform's job is done.
2. **Argo CD** reads `infra/argocd-apps/` from Git (through `root-app`) and installs the platform tools:
   Gateway API + Istio (the front door for traffic), Argo Rollouts (canary releases), Prometheus (metrics),
   metrics-server (CPU numbers for autoscaling), the `dev`/`prod` namespaces with their rules, and **Argo CD itself**.
3. An **ApplicationSet** creates one Argo CD Application for every *app × environment* pair
   (today: `py-app` in `dev` and in `prod`). All apps use **one shared Helm chart**.
4. To release, you change one line (`tag: v3`) in `workloads/apps/py-app/values-prod.yaml` and push.
   Argo CD sees the change within 15 seconds.
5. **Argo Rollouts** starts the new version next to the old one and moves traffic step by step:
   20% → wait → check → 50% → wait → 100%.
6. The check asks **Prometheus**: "What share of requests failed (HTTP 5xx)?" If it is above 5%,
   the release is stopped and all traffic goes back to the old version.

## Main features (what and why)

### Three layers, each with one owner

- **Layer 0 (`terraform/`)**: modules in `modules/{kubernetes,cni,argocd}`, joined in `stacks/platform`, with all
  settings in `envs/local/terraform.tfvars`. It creates `kind`, Calico, the `sops-age` Secret (the decryption key)
  and the **first** install of Argo CD + KSOPS. It then creates `root-app` inside a locked `bootstrap` project,
  using the official `argocd-apps` Helm chart. From then on, Argo CD manages itself from `infra/argocd/values.yaml`.
- **Layer 1 (`infra/`)**: an **App-of-Apps** (one Application that creates the others) installs the Gateway API
  CRDs, Istio, the shared Gateway, Argo Rollouts (with its Gateway API plugin and permissions), Prometheus,
  metrics-server and the tenant namespaces.
- **Layer 2 (`workloads/`)**: one shared Helm chart (`workloads/charts/app`), deployed by a matrix
  `ApplicationSet` (list of apps × list of environments). Each Application reads three sources:
  the chart, the environment's values file (`workloads/apps/<app>/values-<env>.yaml`) and the encrypted
  secret folder (`workloads/apps/<app>/secrets/<env>/`).
- *Why:* Terraform does only what Argo CD cannot do for itself (create the cluster and install Argo CD).
  Everything else lives in Git, so it is reviewed in pull requests and Argo CD fixes drift all the time.

### Teams are kept apart (multi-tenancy)

- Three Argo CD **projects** (rule boxes): `bootstrap` (only for `root-app`), `platform` (the tools) and
  `workloads` (the apps). Apps in `workloads` may deploy only into `dev`/`prod`, may create **no cluster-wide
  objects** (`clusterResourceWhitelist: []`), and may create only the 8 kinds the chart needs (`namespaceResourceWhitelist`). So an app team
  cannot create RBAC rules, ServiceAccounts or quotas to give itself more power.
- The `dev` and `prod` namespaces use **Pod Security Standards `restricted`** (unsafe pods are rejected),
  a `ResourceQuota` (total CPU/memory/pods), a `LimitRange` (default sizes) and a `default-deny-ingress`
  network rule. Only namespaces labelled `tenant: workloads` may attach routes to the shared gateway.
- Calico enforces the network rules. Each app opens traffic only from `istio-system` (the gateway) and
  `monitoring` (Prometheus). Pods do not get a Kubernetes API token.
- Pods are hardened: non-root user `10001`, read-only filesystem (`readOnlyRootFilesystem: true`), no privilege escalation
  (`allowPrivilegeEscalation: false`), all Linux capabilities dropped (`capabilities.drop: [ALL]`), `seccompProfile: RuntimeDefault`, and set CPU/memory `requests`/`limits`.
  Prod also has a `PodDisruptionBudget` and an autoscaler (`HorizontalPodAutoscaler`, 2–6 pods).
  The Rollout does not set `replicas` when the autoscaler is on, so Argo CD and the autoscaler do not fight.

### Secrets: encrypted in Git, per app and per environment

- There are **no plain-text Kubernetes `Secret`s in Git**. Each `workloads/apps/<app>/secrets/<env>/` folder has
  its own `.sops.yaml` (encryption rules), `ksops-generator.yaml`, `kustomization.yaml` and `secret.enc.yaml`
  (values encrypted with `AES256_GCM`, key protected with `age`). CI fails if a plain Secret or an
  unencrypted `*.enc.yaml` is committed.
- Argo CD's `repo-server` decrypts the file **in memory** with KSOPS (`v4.5.1`) and applies `<app>-secret`.
  The plain value is never written to Git or to disk.
- **Hot reload, no restart:** the Secret is mounted as read-only files in `/etc/secrets` (not as environment
  variables). When it changes, the kubelet updates the files in running pods (about 1 minute), and the app
  reads the file again on every request.

### Safe releases (progressive delivery) and automatic rollback

- One shared Istio gateway (`Gateway` in `istio-system`). Each app has its own `HTTPRoute` in `dev`/`prod`.
- Argo Rollouts moves traffic in steps: prod `20% → 30s → check → 50% → 30s → 100%`, dev `50% → 10s → 100%`.
  The steps live in each environment's values file.
- The check is an `AnalysisTemplate` (`<app>-error-rate`, used in prod). It asks Prometheus for the 5xx error
  ratio. If the ratio is above 5%, the release is aborted and traffic goes back to the stable version.
  With no traffic, the query returns 0 (`or vector(0)`), so the check does not fail by mistake.

### Fast feedback and one control panel

- Argo CD checks Git every 15 seconds (`timeout.reconciliation: "15s"`), undoes manual changes (`selfHeal: true`),
  deletes what was removed from Git (`prune: true`) and retries with backoff if something is not ready yet (`SkipDryRunOnMissingResource=true` lets an app sync before its CRD exists).
- `scripts/bootstrap.sh` does the full setup in one command. The `Makefile` has short commands for setup,
  releases, fault injection, secrets and debugging (`make help`).

## High-Level Architecture

How to read it: Terraform (left) creates the cluster. Argo CD pulls from Git and installs everything else.
Traffic comes in through the gateway and is split between the stable and the canary pods.

```mermaid
flowchart LR
  subgraph L0["Layer 0: IaC & Source"]
    TF["Terraform (modules/stacks/envs)"]
    Git["GitHub Repo (main)\ncharts + values + SOPS secrets"]
  end

  subgraph Cluster["kind Cluster (1 CP + 2 Workers · Calico CNI)"]
    subgraph L1["Layer 1: Platform Add-ons (project: platform)"]
      Argo["ArgoCD v3.6 + KSOPS v4.5\n(15s poll · selfHeal)"]
      GW["Istio Gateway (NodePort 30080)\nallowedRoutes: tenant=workloads"]
      Rollouts["Argo Rollouts v1.11\n(Gateway API plugin)"]
      Prom["Prometheus\n(scrapes /metrics)"]
      MS["metrics-server\n(CPU for HPA)"]
    end

    subgraph L2["Layer 2: Tenant Namespace (PSS restricted · default-deny)"]
      Stable["py-app-stable\n(Secret @ /etc/secrets)"]
      Canary["py-app-canary\n(Secret @ /etc/secrets)"]
    end
  end

  Client["Client / curl localhost:80"] --> GW
  TF -->|"Provisions cluster + CNI + ArgoCD"| Cluster
  Git -->|"Pulls manifests + decrypts SOPS"| Argo
  Argo -->|"App-of-Apps"| L1
  Argo -->|"Matrix ApplicationSet (apps x envs)"| L2

  GW -->|"HTTPRoute weighted split"| Stable
  GW -->|"HTTPRoute weighted split"| Canary
  Prom -->|"Scrapes /metrics"| Canary
  Prom -->|"AnalysisTemplate (5xx <= 5%)"| Rollouts
  Rollouts -->|"Adjusts weights / auto-aborts"| GW
  MS -->|"CPU metrics (HPA 2-6)"| Stable
```

## Secret Decryption & Progressive Delivery Flow

How to read it: time goes from top to bottom. A secret-only change updates the files in running pods.
A new version goes through the canary steps and ends in one of two ways: success or rollback.

```mermaid
sequenceDiagram
  participant Dev as Operator / CI
  participant Git as GitHub (main)
  participant Argo as ArgoCD + KSOPS
  participant Rollout as Argo Rollouts
  participant Istio as Istio HTTPRoute
  participant Prom as Prometheus

  Dev->>Git: make promote / make secret-set + git push
  Argo->>Git: Poll (15s) & fetch manifests
  Argo->>Argo: KSOPS decrypts secret.enc.yaml in memory
  Note over Argo: Secret-only change: Secret updated in place,<br/>kubelet refreshes /etc/secrets in running pods (no new revision)
  Argo->>Rollout: Apply new Rollout revision
  Rollout->>Istio: Shift 20% traffic to canary
  Prom->>Rollout: Scrape /metrics -> evaluate error-rate (5xx <= 5%)
  alt Healthy (<= 5% 5xx)
    Rollout->>Istio: Shift 50% -> 100% traffic to new version
  else Anomalous (> 5% 5xx)
    Rollout->>Istio: Abort & revert 100% traffic to stable
  end
```

## Repository Layout

```text
.
├── app/                          # Python 3.15 demo server (standard library only) + tests + non-root Dockerfile
├── scripts/bootstrap.sh          # One-command setup (CLIs, Terraform, images)
├── Makefile                      # Short commands for everything (make help)
├── .github/workflows/ci.yml      # Tests, Terraform validate, Kustomize lint, secret checks
├── terraform/                    # Layer 0 IaC (mKart/mStudio style)
│   ├── envs/local/terraform.tfvars   # all settings in one file
│   ├── modules/{kubernetes,cni,argocd}/  # reusable blocks
│   └── stacks/platform/              # joins the modules in order
├── infra/                        # Layer 1 platform tools (managed by Argo CD)
│   ├── argocd/                   # Argo CD's own Helm values (used by Terraform once, then by Argo CD itself)
│   ├── argocd-apps/              # Projects, one Application per tool (incl. Argo CD), the workloads ApplicationSet
│   ├── argo-rollouts/            # Controller + Gateway API plugin + permissions
│   ├── gateway-api/              # Kubernetes Gateway API CRDs
│   ├── istio/                    # Shared Gateway (NodePort 30080)
│   ├── metrics-server/           # CPU/memory numbers for the autoscaler and kubectl top (pinned v0.9.2)
│   ├── monitoring/               # Small Prometheus
│   └── tenants/                  # dev/prod namespaces (Pod Security restricted, quota, defaults, default-deny)
└── workloads/                    # Layer 2 apps
    ├── charts/app/               # Shared chart: Rollout, Services, HTTPRoute, NetworkPolicy, AnalysisTemplate, PDB, HPA
    └── apps/py-app/
        ├── values-dev.yaml       # tag, replicas, canary steps, secretRev, fault rate
        ├── values-prod.yaml      # same, plus the check step, PDB + HPA
        └── secrets/{dev,prod}/   # .sops.yaml, ksops-generator, secret.enc.yaml, kustomization.yaml
```

## Pinned Versions

Every platform part has a fixed version, so a rebuild gives the same result.

| Component | Version / Source |
|---|---|
| Terraform Providers | `tehcyx/kind ~> 0.13.0`, `hashicorp/helm ~> 3.3.0`, `hashicorp/kubernetes ~> 3.6.0` |
| `kind` / `sops` / `age` | `v0.33.0` / `v3.13.3` / `v1.4.0` |
| Calico (`tigera-operator`) | `v3.33.1` (`https://docs.tigera.io/calico/charts`, CRDs via Server-Side Apply) |
| ArgoCD Helm chart | `10.20.12` (ArgoCD `v3.6.6`, `https://argoproj.github.io/argo-helm`) |
| KSOPS | `viaductoss/ksops:v4.5.1` (distroless `install --with-kustomize`) |
| Istio (`base` + `istiod`) | `1.32.2` (`https://blob.istio.io/istio-release/charts`) |
| Gateway API CRDs | `v1.7.0` |
| Argo Rollouts / Gateway API Plugin | `v1.11.0` / `v0.18.0` |
| `argocd-apps` Helm chart (bootstrap seed) | `2.0.10` (`https://argoproj.github.io/argo-helm`) |
| metrics-server / Prometheus | `v0.9.2` / `v2.55.1` |

## Why We Built It This Way

| Decision | Choice | Why |
|---|---|---|
| **Terraform vs Argo CD** | Terraform: cluster + first Argo CD install. Argo CD: tools + apps | Argo CD cannot create its own cluster or install itself, so Terraform does only that. Everything after is in Git, where Argo CD fixes drift all the time. |
| **Network plugin (CNI)** | Calico (`disable_default_cni = true`) | Enforces `NetworkPolicy` like real clusters do. kind's default network (kindnet) only got basic policy support in kind v0.24. |
| **Secrets** | SOPS + `age` + KSOPS (one `.sops.yaml` per app/env), mounted as files | Works on any cluster, lives in Git, needs no extra secret controller. New values reach running pods without a restart. Easy to move to AWS/GCP KMS keys later. |
| **Traffic routing** | Istio + Kubernetes Gateway API (`HTTPRoute`) | The standard replacement for `Ingress`. The platform team owns the Gateway; each app team owns its routes. |
| **Many apps, many environments** | One shared Helm chart + matrix `ApplicationSet` (apps × envs) with a values file per environment | One chart for every app, no Git branch per environment, no hand-written Argo CD YAML per environment. The difference between dev and prod is one small values file. |
| **Bootstrap seed** | Terraform installs Argo CD once, then creates `root-app` + a `bootstrap` project with the official `argocd-apps` chart | Argo CD cannot create its own first Application. Terraform does only that, then Git takes control (the same pattern as AWS's GitOps Bridge). |
| **Argo CD upgrades** | Argo CD manages itself (`infra/argocd-apps/argocd.yaml`, values in `infra/argocd/values.yaml`); Terraform has `ignore_changes = all` | Argo CD upgrades and settings go through pull requests like everything else. Prune is off and there is no finalizer, so a bad change cannot uninstall Argo CD. |
| **Tools vs apps** | App-of-Apps for the 8 tools (plus Argo CD itself), ApplicationSet for apps × envs | App-of-Apps fits a hand-picked, mixed set of tools and keeps the install order (sync waves). An ApplicationSet fits the same thing repeated many times. |

## Quick Start

**You need on your machine:** `git`, `curl`, `docker` (running), `kubectl`, `helm`, `terraform`.
`scripts/bootstrap.sh` installs `kind`, `sops`, `age` and `kubectl-argo-rollouts` into `~/.local/bin` if they are missing.

```bash
# 1. Point Argo CD at your repo (only needed if you forked it)
make set-repo REPO_URL=https://github.com/<your-user>/ibss-platform.git

# 2. Create kind, Calico, Argo CD + KSOPS, Istio, Rollouts, Prometheus, tenants and the apps
make bootstrap

# 3. Check that all 12 Argo CD Applications are Synced and Healthy
make status
make demo-dev
make demo-prod
```

**What you should see:**

- `make status`: 12 Applications, all `Synced` and `Healthy` (root-app, Argo CD, 8 tools, and `py-app` in dev and prod),
  the two Rollouts, and the gateway `main-gateway` with `PROGRAMMED True`.
- `make demo-dev` / `make demo-prod`: a JSON reply such as
  `{"version": "v2", "env": "prod", "secret_checksum": "…", "pod": "…"}`.
  `secret_checksum` is a short hash of the secret, so you can see when it changes without showing the secret.

*(Optional, for a browser: add `127.0.0.1 dev.demo.local prod.demo.local` to `/etc/hosts` and open
`http://dev.demo.local` / `http://prod.demo.local`.)*

## `Makefile` Commands

Run `make` (or `make help`) for the full list.

| Group | Commands | What they are for |
|---|---|---|
| **Setup & Lifecycle** | `make set-repo`, `make bootstrap`, `make build TAG=<version>`, `make images`, `make init`, `make plan`, `make apply`, `make destroy` | Create, update or delete the whole platform; build and load app images into kind |
| **Observe & Debug** | `make status`, `make sync [NAME=...]`, `make argocd-pass`, `make ui`, `make prom-ui`, `make rollouts-ui [ENV=...]`, `make rollout-watch [ENV=...]`, `make logs [ENV=...]`, `make events [ENV=...]` | See what runs, open the UIs, watch a canary, read logs and events |
| **Release & Fault** | `make promote APP=py-app ENV=prod TAG=v2`, `make fault APP=py-app ENV=prod RATE=0.5` | Change the image tag or the fake error rate in the values file (you then commit and push) |
| **Secrets (SOPS)** | `make secret-edit [APP=...] [ENV=...]`, `make secret-set`, `make secret-rotate`, `make secret-view` | Edit, set, rotate or read an encrypted secret |
| **Test & Validate** | `make fmt`, `make test`, `make validate` | Format, run unit tests, check Terraform and Kustomize files |
| **Live Demo** | `make demo-dev`, `make demo-prod`, `make demo-traffic`, `make demo-drift` | Call the app, send 60 requests, or make a manual change for Argo CD to undo |

The `promote`, `fault` and `secret-*` commands only edit files. They never change the cluster directly:
the change goes through Git and Argo CD, which is the GitOps rule.

## 15-Minute Live Demo Runbook

1. **Show a healthy platform:** `make status`, `make demo-dev`, `make demo-prod`, `make ui` (`http://localhost:8080`).

2. **Canary release** (prod already runs `v2`, so build and release a new tag):
   ```bash
   make build TAG=v3
   make promote APP=py-app ENV=prod TAG=v3
   git add workloads/ && git commit -m "chore(prod): promote py-app to v3" && git push
   make rollout-watch
   ```
   *What to look for:* the Rollout moves through the steps (20% → pause → analysis → 50% → pause → 100%).
   At the end, `make demo-prod` shows `"version": "v3"`.

3. **Change a secret in one environment:**
   ```bash
   make secret-set APP=py-app ENV=prod KEY=APP_SECRET VALUE=rotated-v2
   git add workloads/ && git commit -m "chore(prod): rotate APP_SECRET" && git push
   make demo-prod   # secret_checksum changes in ~1-2 min, no pod restart (Secret is a volume at /etc/secrets); dev stays unchanged
   # make secret-rotate does the same plus a secretRev bump to force a rolling restart
   ```
   *What to look for:* the `secret_checksum` changes but the `pod` name stays the same (no restart).
   `make demo-dev` still shows the old checksum.

4. **Drift detection and self-healing:**
   ```bash
   make demo-drift  # scales the dev Rollout to 5; watch Argo CD set it back to 1 (prod replicas are owned by the HPA)
   ```
   *What to look for:* the pod count goes to 5, then back to 1 within seconds, because Git says 1.

5. **Bonus: automatic rollback based on metrics:**
   ```bash
   make promote APP=py-app ENV=prod TAG=v2-bad
   make fault APP=py-app ENV=prod RATE=0.5
   git add workloads/ && git commit -m "test(prod): trigger canary rollback" && git push
   make demo-traffic  # Prometheus sees >5% 5xx -> Argo Rollouts aborts and goes back to stable
   ```
   *What to look for:* some requests show `[http=500]` while the canary gets 20% of the traffic. The analysis
   fails, the Rollout shows `Degraded`/aborted, and all requests go back to the stable version. To finish, fix the
   tag and the fault in Git (`make promote … TAG=v3`, `make fault … RATE=0`) and push.

## Promotion Flow (dev → prod)

A new version always goes to **dev first**, and the **same tag** then goes to prod. Each move is one small Git
change, so it is reviewed in a pull request and can be undone with `git revert`.

```bash
# 1. Build the new version and release it to dev
make build TAG=v3
make promote APP=py-app ENV=dev TAG=v3
git add workloads/ && git commit -m "chore(dev): promote py-app to v3" && git push

# 2. Check dev: the reply shows "version": "v3"
make demo-dev

# 3. Release the same tag to prod (canary with the metric check)
make promote APP=py-app ENV=prod TAG=v3
git add workloads/ && git commit -m "chore(prod): promote py-app to v3" && git push
make rollout-watch
```

**What is automatic and what is not:**

| Step | Who does it |
|---|---|
| Deploying after a Git change (both environments) | Argo CD, automatically, within 15 seconds |
| Moving traffic step by step inside an environment | Argo Rollouts, automatically (dev: `50% → 10s → 100%`; prod: `20% → 30s → check → 50% → 30s → 100%`) |
| Rolling back a bad version in prod | Argo Rollouts, automatically, when the 5xx ratio is above 5% |
| Moving a version from dev to prod | A person, with one reviewed Git change. This is on purpose: prod changes stay visible and approved |

To make dev → prod automatic later, add Argo CD Image Updater or Kargo. They write the same Git change
for you (for example after dev has been healthy for some time), so the GitOps flow stays the same.

## Adding an App or Environment

**A new app** (for example `njs-app`):

1. Add one entry (`name`, `image`, `port`, `hostPrefix`) to the app list in `infra/argocd-apps/workloads-appset.yaml`.
2. Create `workloads/apps/<app>/values-<env>.yaml` for every environment (copy from `py-app`).
3. Create `workloads/apps/<app>/secrets/<env>/` for every environment. Copy `.sops.yaml`, `kustomization.yaml`
   and `ksops-generator.yaml` from `py-app`.
4. Write a **plain-text** `secret.enc.yaml` with a Secret named `<app>-secret`, then encrypt it **from inside
   that folder**: `(cd workloads/apps/<app>/secrets/<env> && sops -e -i secret.enc.yaml)`.
   sops looks for `.sops.yaml` in the current folder, and it refuses to encrypt a file that is already encrypted.
5. Commit and push. The ApplicationSet creates the new Applications automatically.

**A new environment or region:** add one entry (`region`, `env`, `namespace`, `server`) to the environment list
in the same file, then add `values-<env>.yaml` and `secrets/<env>/` for every app.

**In the app code:** read secrets with `read_secret("KEY")`. It reads the file in `/etc/secrets` and falls back
to an environment variable for local runs.

## Managing Secrets & Multiple Recipients (`age`)

Never share private keys (`~/.config/sops/age/keys.txt`). Each teammate creates their own `age` key pair
(`age-keygen`) and sends only their **public key** (`age1...`). Add it as another recipient in that app/env's `.sops.yaml`:

```yaml
creation_rules:
  - path_regex: .*\.enc\.yaml$
    encrypted_regex: ^(data|stringData)$
    age: >-
      age1693nvualt4z7nlu8gyxrupg55deedel5vzz2a2mmq8s839d9dvjs8wq97t,
      age1teammatepublickeyexample000000000000000000000000000000000
```

Then encrypt the data key again for all recipients. Run it inside the folder so sops finds that folder's `.sops.yaml`:

```bash
(cd workloads/apps/py-app/secrets/dev && sops updatekeys secret.enc.yaml)
```

New keys must be the classic X25519 type (`age-keygen -pq=false`). age 1.3 and newer create post-quantum
`age1pq…` keys by default, and sops cannot use those yet.

To remove someone, delete their public key from `.sops.yaml`, run `sops updatekeys` again, and rotate the
secrets with `make secret-rotate` (they may have seen the old values).

## Troubleshooting

| Problem | What to check |
|---|---|
| Argo CD app is `Unknown` / `ComparisonError` | `kubectl logs -n argocd deploy/argocd-repo-server --tail=50` |
| `Request has been terminated` in the Argo CD UI | Run `make ui` again after the `argocd-server` pod restarts |
| `localhost:80` does not answer | `kubectl get gateway,svc -n istio-system` (`main-gateway` must be `Programmed`) |
| `kind` cannot use ports `80`/`443` | Make sure no other local cluster (for example `k3s`/Traefik) uses `80`/`443` |
| You want to look at Prometheus metrics | `make prom-ui` → `http://localhost:9090` |
| A secret change does not show in the app | Wait 1–2 min for the kubelet to update the files; check `kubectl exec -n <env> <pod> -- ls /etc/secrets`. A manual `kubectl edit secret` is undone by Argo CD self-heal, so change it in Git |
| You want to change Argo CD itself | Edit `infra/argocd/values.yaml` or `targetRevision` in `infra/argocd-apps/argocd.yaml` and push. `terraform apply` does not change Argo CD after the first install (`ignore_changes`). Keep `argocd_chart_version` in tfvars equal to `targetRevision`, so a fresh bootstrap installs the same version |
| Prod canary is `Degraded` after an automatic abort | This is expected: Argo Rollouts does not fix an abort by itself. Fix the tag or fault in Git (`make promote` / `make fault RATE=0`) and push |

## Production Scaling Roadmap

What would change for 20+ services on a cloud cluster (EKS/GKE/AKS):

- **A separate encryption key per team/environment:** replace the shared local `age` key with per-environment
  AWS/GCP KMS keys in each `.sops.yaml`.
- **Per-team Argo CD login (SSO) and projects:** split the `workloads` project per team, linked to OIDC groups.
- **Automatic image releases:** replace local `kind`/`ctr` image loading with GHCR/ECR + Argo CD Image Updater.
- **Storage and high availability:** give Prometheus persistent storage, run several `argocd-repo-server`
  copies, and use a `LoadBalancer` Service for the gateway.
- **Many clusters:** label the Argo CD cluster Secrets and use the cluster generator in the ApplicationSets
  (Argo CD's recommended pattern).

## Best-Practices Check (December 2026)

Checked against current Argo CD, AWS GitOps Bridge, SOPS and HashiCorp guidance.

| Practice | Status |
|---|---|
| Environments are folders/values files on one branch, not one branch per environment | ✅ |
| Terraform installs Argo CD once + one root App-of-Apps, then Git takes control | ✅ (with the official `argocd-apps` chart) |
| Argo CD manages its own install from Git | ✅ (`ignore_changes` in Terraform, prune off, no finalizer) |
| App-of-Apps for a hand-picked set of tools, ApplicationSet for repeated things | ✅ |
| One shared generic chart for services | ✅ (`workloads/charts/app`) |
| Manifests at most ~4 folders deep; one tool (Helm *or* Kustomize) per Argo CD app | ✅ |
| Every platform component pinned (no `latest`) | ✅ (only the CI runner uses `ubuntu-latest`) |
| One root `.sops.yaml` with a `path_regex` rule per environment | ⏳ planned (today: one `.sops.yaml` per environment folder) |
| No unused code: 3 unused Terraform module outputs; image-build logic repeated in `bootstrap.sh` and `Makefile` | ⏳ planned |
| A separate encryption key per environment | ⏳ planned (dev and prod share one `age` key) |

Not done **on purpose**:

- Joining the tool Applications into one ApplicationSet: it would lose the install order (sync waves) across
  the mixed Helm and Git sources.
- Using plain folders instead of single-file `kustomization.yaml`s: it would remove the `kubectl kustomize` check in CI.
- Flattening the Terraform modules: it would lose the easy swap from the kind module to an EKS module.

## Words used in this README

| Word | Meaning |
|---|---|
| **GitOps** | Git is the one place that says what should run. A tool in the cluster pulls from Git and makes the cluster match it. |
| **Drift** | The cluster no longer matches Git, for example after a manual change. |
| **Reconcile / self-heal** | Compare Git with the cluster and fix the difference. Self-heal undoes manual changes. |
| **Prune** | Delete objects that were removed from Git. |
| **Application / App-of-Apps** | An Argo CD Application deploys one folder or chart. An App-of-Apps is an Application whose job is to create other Applications. |
| **ApplicationSet** | A template that creates many Applications from lists (here: apps × environments). |
| **AppProject (project)** | A rule box in Argo CD: which repos, namespaces and object kinds its Applications may use. |
| **Sync wave** | An order number. Lower waves are installed first (for example CRDs before the things that use them). |
| **CRD** | A new object type added to Kubernetes (for example `Rollout` or `Gateway`). |
| **CNI** | The network plugin that gives pods their network (here: Calico). |
| **Gateway / HTTPRoute** | The Gateway is the shared entry point for traffic. An HTTPRoute is an app's rule: which host name goes to which Service. |
| **Canary release** | Send a small share of users to the new version first, check it, then send everyone. |
| **AnalysisTemplate** | The metric check that decides "continue" or "roll back" during a canary. |
| **NetworkPolicy** | A firewall rule between pods. |
| **Pod Security Standards (PSS)** | Built-in Kubernetes rules that reject unsafe pods, for example pods running as root. |
| **HPA / PDB** | HPA adds or removes pods based on CPU. PDB keeps a minimum number of pods running during maintenance. |
| **SOPS / age / KSOPS** | SOPS encrypts the values inside a YAML file. age is the key pair (public key encrypts, private key decrypts). KSOPS lets Argo CD decrypt SOPS files. |
| **Idempotent** | Safe to run twice: the second run changes nothing. |
