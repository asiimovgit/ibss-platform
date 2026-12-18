variable "cluster_name" {
  description = "Name of the Kubernetes cluster."
  type        = string
  default     = "gitops-platform"
}

variable "worker_count" {
  description = "Number of worker nodes."
  type        = number
  default     = 2
}

variable "pod_subnet" {
  description = "Pod CIDR block for Calico CNI."
  type        = string
  default     = "192.168.0.0/16"
}

variable "calico_version" {
  description = "Tigera Operator Helm chart version."
  type        = string
  default     = "v3.29.1"
}

variable "argocd_chart_version" {
  description = "ArgoCD Helm chart version."
  type        = string
  default     = "7.7.16"
}

variable "repo_url" {
  description = "GitOps repository URL synced by ArgoCD."
  type        = string
}

variable "target_revision" {
  description = "Git revision synced by ArgoCD."
  type        = string
  default     = "main"
}

variable "sops_age_key_file" {
  description = "Path to local age private key file."
  type        = string
  default     = "~/.config/sops/age/keys.txt"
}
