variable "namespace" {
  description = "Namespace where ArgoCD is installed."
  type        = string
  default     = "argocd"
}

variable "argocd_chart_version" {
  description = "ArgoCD Helm chart version."
  type        = string
  default     = "7.7.16"
}

variable "ksops_image" {
  description = "KSOPS container image for SOPS decryption in repo-server."
  type        = string
  default     = "viaductoss/ksops:v4.3.2"
}

variable "sops_age_key_file" {
  description = "Path to local age private key file."
  type        = string
}

variable "repo_url" {
  description = "GitOps repository URL."
  type        = string
}

variable "target_revision" {
  description = "Git revision synced by the root Application."
  type        = string
  default     = "main"
}

variable "root_app_path" {
  description = "Path in repository containing child ArgoCD Applications."
  type        = string
  default     = "infra/argocd-apps"
}
