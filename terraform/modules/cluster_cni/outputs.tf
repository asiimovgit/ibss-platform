output "cni_namespace" {
  description = "Namespace hosting the CNI operator."
  value       = helm_release.calico.namespace
}

output "cni_status" {
  description = "Helm release status of the CNI."
  value       = helm_release.calico.status
}
