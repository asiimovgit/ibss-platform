module "kubernetes" {
  source = "../../modules/kubernetes"

  cluster_name    = var.cluster_name
  worker_count    = var.worker_count
  pod_subnet      = var.pod_subnet
  http_node_port  = var.http_node_port
  https_node_port = var.https_node_port
}

module "cni" {
  source = "../../modules/cni"

  calico_version = var.calico_version
  pod_subnet     = var.pod_subnet

  depends_on = [module.kubernetes]
}

module "argocd" {
  source = "../../modules/argocd"

  namespace            = var.argocd_namespace
  argocd_chart_version = var.argocd_chart_version
  ksops_image          = var.ksops_image
  sops_age_key_file    = var.sops_age_key_file
  repo_url             = var.repo_url
  target_revision      = var.target_revision
  root_app_path        = var.root_app_path

  depends_on = [module.cni]
}
