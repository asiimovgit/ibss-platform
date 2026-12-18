resource "kubernetes_namespace" "tigera_operator" {
  metadata {
    name = "tigera-operator"
  }

  depends_on = [kind_cluster.this]
}

resource "helm_release" "calico" {
  name       = "calico"
  repository = "https://docs.tigera.io/calico/charts"
  chart      = "tigera-operator"
  version    = "v3.29.1"
  namespace  = kubernetes_namespace.tigera_operator.metadata[0].name
  wait       = true
  timeout    = 600

  set {
    name  = "installation.calicoNetwork.ipPools[0].cidr"
    value = "192.168.0.0/16"
  }

  depends_on = [kubernetes_namespace.tigera_operator]
}
