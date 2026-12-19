output "argocd_namespace" {
  description = "Namespace where ArgoCD is deployed."
  value       = kubernetes_namespace_v1.argocd.metadata[0].name
}

output "root_app_release" {
  description = "Helm release name for the root Application."
  value       = helm_release.root_app.name
}
