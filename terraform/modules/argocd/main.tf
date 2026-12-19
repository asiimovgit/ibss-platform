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

  values = [
    yamlencode({
      configs = {
        params = {
          "server.insecure" = true
        }
        cm = {
          "kustomize.buildOptions" = "--enable-alpha-plugins --enable-exec"
          "timeout.reconciliation" = "15s"
        }
      }
      repoServer = {
        env = [
          {
            name  = "SOPS_AGE_KEY_FILE"
            value = "/sops-age/keys.txt"
          },
          {
            name  = "XDG_CONFIG_HOME"
            value = "/.config"
          }
        ]
        volumes = [
          {
            name     = "custom-tools"
            emptyDir = {}
          },
          {
            name = "sops-age"
            secret = {
              secretName = kubernetes_secret_v1.sops_age.metadata[0].name
            }
          }
        ]
        initContainers = [
          {
            name    = "install-ksops"
            image   = var.ksops_image
            command = ["/usr/local/bin/ksops", "install", "--with-kustomize", "/custom-tools"]
            volumeMounts = [
              {
                name      = "custom-tools"
                mountPath = "/custom-tools"
              }
            ]
          }
        ]
        volumeMounts = [
          {
            name      = "custom-tools"
            mountPath = "/usr/local/bin/ksops"
            subPath   = "ksops"
          },
          {
            name      = "custom-tools"
            mountPath = "/.config/kustomize/plugin/viaduct.ai/v1/ksops/ksops"
            subPath   = "ksops"
          },
          {
            name      = "sops-age"
            mountPath = "/sops-age"
            readOnly  = true
          }
        ]
      }
    })
  ]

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
