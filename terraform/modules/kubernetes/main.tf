resource "kind_cluster" "platform" {
  name           = var.cluster_name
  wait_for_ready = false

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    networking {
      disable_default_cni = true
      pod_subnet          = var.pod_subnet
    }

    node {
      role = "control-plane"

      extra_port_mappings {
        container_port = var.http_node_port
        host_port      = 80
        protocol       = "TCP"
      }

      extra_port_mappings {
        container_port = var.https_node_port
        host_port      = 443
        protocol       = "TCP"
      }
    }

    dynamic "node" {
      for_each = range(var.worker_count)
      content {
        role = "worker"
      }
    }
  }
}
