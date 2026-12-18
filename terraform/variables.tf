variable "cluster_name" {
  description = "Name of the local kind cluster."
  type        = string
  default     = "gitops-platform"
}

variable "repo_url" {
  description = "Git repository URL synced by ArgoCD."
  type        = string
}

variable "target_revision" {
  description = "Git branch, tag, or commit synced by ArgoCD."
  type        = string
  default     = "main"
}

variable "sops_age_key_file" {
  description = "Path to local age private key file for KSOPS decryption."
  type        = string
  default     = "~/.config/sops/age/keys.txt"
}
