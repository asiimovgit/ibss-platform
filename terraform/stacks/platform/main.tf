module "kubernetes" {
  source = "../../modules/kubernetes"

  cluster_name = var.cluster_name
  worker_count = var.worker_count
  pod_subnet   = var.pod_subnet
}

module "cni" {
  source = "../../modules/cni"

  calico_version = var.calico_version
  pod_subnet     = var.pod_subnet

  depends_on = [module.kubernetes]
}

module "argocd" {
  source = "../../modules/argocd"

  argocd_chart_version = var.argocd_chart_version
  sops_age_key_file    = var.sops_age_key_file
  repo_url             = var.repo_url
  target_revision      = var.target_revision

  depends_on = [module.cni]
}
