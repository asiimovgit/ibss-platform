variable "cluster_name" {
  description = "Name of the Kubernetes cluster."
  type        = string
}

variable "pod_subnet" {
  description = "Pod CIDR block for the CNI."
  type        = string
  default     = "192.168.0.0/16"
}

variable "worker_count" {
  description = "Number of worker nodes."
  type        = number
  default     = 2
}

variable "http_node_port" {
  description = "NodePort mapped to host port 80 for Gateway traffic."
  type        = number
  default     = 30080
}

variable "https_node_port" {
  description = "NodePort mapped to host port 443 for Gateway traffic."
  type        = number
  default     = 30443
}
