cluster_name         = "gitops-platform"
worker_count         = 2
pod_subnet           = "192.168.0.0/16"
calico_version       = "v3.29.1"
argocd_chart_version = "7.7.16"
target_revision      = "main"
sops_age_key_file    = "~/.config/sops/age/keys.txt"
