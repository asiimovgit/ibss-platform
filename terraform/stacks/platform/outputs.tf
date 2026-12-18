output "cluster_name" {
  description = "Provisioned Kubernetes cluster name."
  value       = module.kubernetes.cluster_name
}

output "argocd_namespace" {
  description = "ArgoCD installation namespace."
  value       = module.argocd.argocd_namespace
}
