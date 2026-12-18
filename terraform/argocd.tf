resource "kubernetes_namespace" "argocd" {
  metadata {
    name = "argocd"
  }

  depends_on = [helm_release.calico]
}

resource "kubernetes_secret" "sops_age" {
  metadata {
    name      = "sops-age"
    namespace = kubernetes_namespace.argocd.metadata[0].name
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
  version    = "7.7.16"
  namespace  = kubernetes_namespace.argocd.metadata[0].name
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
              secretName = kubernetes_secret.sops_age.metadata[0].name
            }
          }
        ]
        initContainers = [
          {
            name    = "install-ksops"
            image   = "viaductoss/ksops:v4.3.2"
            command = ["/bin/sh", "-c"]
            args    = ["cp /usr/local/bin/ksops /custom-tools/ksops"]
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
            name      = "sops-age"
            mountPath = "/sops-age"
            readOnly  = true
          }
        ]
      }
    })
  ]

  depends_on = [kubernetes_secret.sops_age]
}

resource "helm_release" "root_app" {
  name      = "argocd-root-app"
  chart     = "${path.module}/charts/root-app"
  namespace = kubernetes_namespace.argocd.metadata[0].name
  wait      = false

  set {
    name  = "repoURL"
    value = var.repo_url
  }

  set {
    name  = "targetRevision"
    value = var.target_revision
  }

  depends_on = [helm_release.argocd]
}
