# Layer-0 Terraform IaC

Terraform owns **only Layer-0 bootstrap**. Everything inside the cluster (Gateway API, Istio, Argo Rollouts, Prometheus, and `dev`/`prod` workloads) is managed by ArgoCD.

```text
terraform/
├── modules/
│   ├── kubernetes/   # kind cluster (1 control-plane + N workers, ports 80/443)
│   ├── cni/          # Calico CNI for real NetworkPolicy enforcement
│   └── argocd/       # argocd namespace, sops-age Secret, ArgoCD (first install) + bootstrap project & root-app (argocd-apps chart)
├── stacks/
│   └── platform/     # Wires modules: kubernetes -> cni -> argocd
└── envs/
    └── local/
        └── terraform.tfvars
```

## Run Manually
```bash
terraform -chdir=terraform/stacks/platform init
terraform -chdir=terraform/stacks/platform validate
terraform -chdir=terraform/stacks/platform apply \
  -var-file=../../envs/local/terraform.tfvars \
  -var="repo_url=https://github.com/asiimovgit/ibss-platform.git"
```

## Latest Providers
- `tehcyx/kind` `~> 0.13.0`
- `hashicorp/helm` `~> 3.3.0`
- `hashicorp/kubernetes` `~> 3.6.0`
