resource "kubernetes_namespace_v1" "tigera_operator" {
  metadata {
    name = "tigera-operator"
  }
}

# As of Calico v3.32+, CRDs live in a separate chart from tigera-operator.
resource "helm_release" "calico_crds" {
  name       = "calico-crds"
  repository = "https://docs.tigera.io/calico/charts"
  chart      = "crd.projectcalico.org.v1"
  version    = var.calico_version
  namespace  = kubernetes_namespace_v1.tigera_operator.metadata[0].name
  wait       = true
  timeout    = 300

  depends_on = [kubernetes_namespace_v1.tigera_operator]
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
      name  = "installation.kubernetesProvider"
      value = "Kind"
    },
    {
      name  = "installation.calicoNetwork.ipPools[0].cidr"
      value = var.pod_subnet
    }
  ]

  depends_on = [helm_release.calico_crds]
}
