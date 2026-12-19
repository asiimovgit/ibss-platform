resource "kubernetes_namespace_v1" "tigera_operator" {
  metadata {
    name = "tigera-operator"
  }
}

resource "helm_release" "calico" {
  name       = "calico"
  repository = "https://docs.tigera.io/calico/charts"
  chart      = "tigera-operator"
  version    = var.calico_version
  namespace  = kubernetes_namespace_v1.tigera_operator.metadata[0].name
  wait       = true
  timeout    = 600

  set = [
    {
      name  = "installation.calicoNetwork.ipPools[0].cidr"
      value = var.pod_subnet
    }
  ]

  depends_on = [kubernetes_namespace_v1.tigera_operator]
}
