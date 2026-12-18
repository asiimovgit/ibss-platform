module "cluster" {
  source = "../../modules/cluster"

  cluster_name = var.cluster_name
  worker_count = var.worker_count
  pod_subnet   = var.pod_subnet
}

module "cluster_cni" {
  source = "../../modules/cluster_cni"

  calico_version = var.calico_version
  pod_subnet     = var.pod_subnet

  depends_on = [module.cluster]
}

module "gitops_engine" {
  source = "../../modules/gitops_engine"

  argocd_chart_version = var.argocd_chart_version
  sops_age_key_file    = var.sops_age_key_file
  repo_url             = var.repo_url
  target_revision      = var.target_revision

  depends_on = [module.cluster_cni]
}
