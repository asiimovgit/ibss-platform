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

# Bootstrap seed: the bootstrap AppProject + the root App-of-Apps, via the official argocd-apps chart.
resource "helm_release" "root_app" {
  name       = "argocd-root-app"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = "2.0.10"
  namespace  = kubernetes_namespace_v1.argocd.metadata[0].name
  wait       = false

  values = [
    yamlencode({
      # root-app may only create Argo CD objects in the argocd namespace; no cluster-wide objects
      # (an absent clusterResourceWhitelist denies them all).
      projects = {
        bootstrap = {
          namespace   = "argocd"
          description = "Root App-of-Apps only; may create Argo CD objects in the argocd namespace and nothing else"
          sourceRepos = [var.repo_url]
          destinations = [{
            namespace = "argocd"
            server    = "https://kubernetes.default.svc"
          }]
          namespaceResourceWhitelist = [
            for kind in ["Application", "ApplicationSet", "AppProject"] : { group = "argoproj.io", kind = kind }
          ]
        }
      }
      applications = {
        root-app = {
          namespace  = "argocd"
          finalizers = ["resources-finalizer.argocd.argoproj.io"]
          project    = "bootstrap"
          source = {
            repoURL        = var.repo_url
            targetRevision = var.target_revision
            path           = var.root_app_path
          }
          destination = {
            server    = "https://kubernetes.default.svc"
            namespace = "argocd"
          }
          syncPolicy = {
            automated = {
              prune    = true
              selfHeal = true
            }
          }
        }
      }
    })
  ]

  depends_on = [helm_release.argocd]
}
