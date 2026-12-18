output "cluster_name" {
  description = "Provisioned Kubernetes cluster name."
  value       = module.cluster.cluster_name
}

output "argocd_namespace" {
  description = "ArgoCD installation namespace."
  value       = module.gitops_engine.argocd_namespace
}
