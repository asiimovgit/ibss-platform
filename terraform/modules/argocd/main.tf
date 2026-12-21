resource "kubernetes_namespace_v1" "argocd" {
  metadata {
    name = var.namespace
  }
}

resource "kubernetes_secret_v1" "sops_age" {
  metadata {
    name      = "sops-age"
    namespace = kubernetes_namespace_v1.argocd.metadata[0].name
  }

  data = {
    "keys.txt" = file(pathexpand(var.sops_age_key_file))
  }

  type = "Opaque"
}

resource "helm_release" "argocd" {
  name       = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argo-cd"
  version    = var.argocd_chart_version
  namespace  = kubernetes_namespace_v1.argocd.metadata[0].name
  wait       = true
  timeout    = 600

  # Same values file Argo CD uses to manage itself (infra/argocd-apps/argocd.yaml).
  values = [file("${path.module}/../../../infra/argocd/values.yaml")]

  # First install only: after bootstrap, Argo CD owns its own upgrades and config through Git.
  lifecycle {
    ignore_changes = all
  }

  depends_on = [kubernetes_secret_v1.sops_age]
}

resource "helm_release" "root_app" {
  name      = "argocd-root-app"
  chart     = "${path.module}/../../charts/root-app"
  namespace = kubernetes_namespace_v1.argocd.metadata[0].name
  wait      = false

  set = [
    {
      name  = "repoURL"
      value = var.repo_url
    },
    {
      name  = "targetRevision"
      value = var.target_revision
    },
    {
      name  = "path"
      value = var.root_app_path
    }
  ]

  depends_on = [helm_release.argocd]
}
