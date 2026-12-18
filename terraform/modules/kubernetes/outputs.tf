output "cluster_name" {
  description = "Provisioned cluster name."
  value       = kind_cluster.platform.name
}

output "endpoint" {
  description = "Kubernetes API server endpoint."
  value       = kind_cluster.platform.endpoint
}

output "client_certificate" {
  description = "Client certificate for Kubernetes API auth."
  value       = kind_cluster.platform.client_certificate
  sensitive   = true
}

output "client_key" {
  description = "Client key for Kubernetes API auth."
  value       = kind_cluster.platform.client_key
  sensitive   = true
}

output "cluster_ca_certificate" {
  description = "Cluster CA certificate."
  value       = kind_cluster.platform.cluster_ca_certificate
  sensitive   = true
}
