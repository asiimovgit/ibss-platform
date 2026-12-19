variable "cluster_name" {}
variable "worker_count" {}
variable "pod_subnet" {}
variable "http_node_port" {}
variable "https_node_port" {}

variable "calico_version" {}

variable "argocd_namespace" {}
variable "argocd_chart_version" {}
variable "ksops_image" {}
variable "repo_url" {}
variable "target_revision" {}
variable "root_app_path" {}
variable "sops_age_key_file" {}
