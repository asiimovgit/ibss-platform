# Cluster (modules/kubernetes)
variable "cluster_name" {
  description = "Name of the Kubernetes cluster."
  type        = string
}

variable "worker_count" {
  description = "Number of worker nodes."
  type        = number
}

variable "pod_subnet" {
  description = "Pod CIDR block for Calico CNI."
  type        = string
}

variable "http_node_port" {
  description = "NodePort mapped to host port 80 for Gateway traffic."
  type        = number
}

variable "https_node_port" {
  description = "NodePort mapped to host port 443 for Gateway traffic."
  type        = number
}

# CNI (modules/cni)
variable "calico_version" {
  description = "Tigera Operator Helm chart version."
  type        = string
}

# GitOps Engine (modules/argocd)
variable "argocd_namespace" {
  description = "Namespace where ArgoCD is installed."
  type        = string
}

variable "argocd_chart_version" {
  description = "ArgoCD Helm chart version."
  type        = string
}

variable "ksops_image" {
  description = "KSOPS container image for SOPS decryption in repo-server."
  type        = string
}

variable "repo_url" {
  description = "GitOps repository URL synced by ArgoCD."
  type        = string
}

variable "target_revision" {
  description = "Git revision synced by ArgoCD."
  type        = string
}

variable "root_app_path" {
  description = "Path in repository containing child ArgoCD Applications."
  type        = string
}

variable "sops_age_key_file" {
  description = "Path to local age private key file."
  type        = string
}
