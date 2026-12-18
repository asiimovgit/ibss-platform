variable "calico_version" {
  description = "Tigera Operator Helm chart version."
  type        = string
  default     = "v3.29.1"
}

variable "pod_subnet" {
  description = "Pod CIDR block matching the cluster networking config."
  type        = string
  default     = "192.168.0.0/16"
}
