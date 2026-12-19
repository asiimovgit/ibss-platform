resource "kubernetes_namespace_v1" "tigera_operator" {
  metadata {
    name = "tigera-operator"
  }
}

# As of Calico v3.32+, CRDs live in a separate chart and exceed Kubernetes'
# 1 MiB Helm release Secret limit; apply via Server-Side Apply per Tigera docs.
resource "terraform_data" "calico_crds" {
  input = var.calico_version

  provisioner "local-exec" {
    command = "helm template calico-crds crd.projectcalico.org.v1 --repo https://docs.tigera.io/calico/charts --version ${var.calico_version} | kubectl apply --server-side --force-conflicts -f -"
  }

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

  depends_on = [terraform_data.calico_crds]
}
