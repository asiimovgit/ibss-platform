# Cluster (modules/kubernetes)
cluster_name    = "gitops-platform"
worker_count    = 2
pod_subnet      = "192.168.0.0/16"
http_node_port  = 30080
https_node_port = 30443

# CNI (modules/cni)
calico_version = "v3.33.1"

# GitOps Engine (modules/argocd)
argocd_namespace     = "argocd"
argocd_chart_version = "10.20.12" # first install only; later upgrades: infra/argocd-apps/argocd.yaml
repo_url             = "https://github.com/asiimovgit/ibss-platform.git"
target_revision      = "main"
root_app_path        = "infra/argocd-apps"
sops_age_key_file    = "~/.config/sops/age/keys.txt"
