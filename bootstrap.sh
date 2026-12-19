#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.local/bin:${PATH}"
mkdir -p "${HOME}/.local/bin"

CLUSTER_NAME="${CLUSTER_NAME:-gitops-platform}"
TARGET_REVISION="${TARGET_REVISION:-main}"
SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${HOME}/.config/sops/age/keys.txt}"
REPO_URL="${1:-${REPO_URL:-$(git remote get-url origin 2>/dev/null || true)}}"

if [[ -z "${REPO_URL}" ]]; then
  echo "ERROR: No Git remote found. Pass repo URL as argument: ./bootstrap.sh https://github.com/<user>/ibss-platform.git"
  exit 1
fi

# Convert SSH remote to HTTPS so ArgoCD can pull public repos without SSH keys
if [[ "${REPO_URL}" =~ ^git@github\.com:(.+)$ ]]; then
  REPO_URL="https://github.com/${BASH_REMATCH[1]}"
fi

if ! docker info >/dev/null 2>&1; then
  echo "ERROR: Docker daemon is not running or not reachable."
  exit 1
fi

if grep -q "YOUR_ORG/ibss-platform.git" infra/argocd-apps/*.yaml; then
  echo "ERROR: infra/argocd-apps/*.yaml still contains placeholder YOUR_ORG/ibss-platform.git."
  echo "Run: make set-repo REPO_URL=${REPO_URL} && git add infra/argocd-apps/ && git commit -m 'chore: set repo URL' && git push"
  exit 1
fi

install_cli() {
  if ! command -v kind >/dev/null 2>&1; then
    echo "Installing kind..."
    curl -fsSL https://kind.sigs.k8s.io/dl/v0.33.0/kind-linux-amd64 -o "${HOME}/.local/bin/kind"
    chmod +x "${HOME}/.local/bin/kind"
  fi

  if ! command -v sops >/dev/null 2>&1; then
    echo "Installing sops..."
    curl -fsSL https://github.com/getsops/sops/releases/download/v3.13.3/sops-v3.13.3.linux.amd64 -o "${HOME}/.local/bin/sops"
    chmod +x "${HOME}/.local/bin/sops"
  fi

  if ! command -v age-keygen >/dev/null 2>&1; then
    echo "Installing age..."
    curl -fsSL https://github.com/FiloSottile/age/releases/download/v1.4.0/age-v1.4.0-linux-amd64.tar.gz | tar -xz -C /tmp
    mv /tmp/age/age /tmp/age/age-keygen "${HOME}/.local/bin/"
    rm -rf /tmp/age
  fi

  if ! command -v kubectl-argo-rollouts >/dev/null 2>&1; then
    echo "Installing kubectl-argo-rollouts..."
    curl -fsSL https://github.com/argoproj/argo-rollouts/releases/download/v1.11.0/kubectl-argo-rollouts-linux-amd64 -o "${HOME}/.local/bin/kubectl-argo-rollouts"
    chmod +x "${HOME}/.local/bin/kubectl-argo-rollouts"
  fi
}

ensure_age_key() {
  mkdir -p "$(dirname "${SOPS_AGE_KEY_FILE}")"
  if [[ ! -f "${SOPS_AGE_KEY_FILE}" ]]; then
    echo "Generating age key at ${SOPS_AGE_KEY_FILE}..."
    age-keygen -o "${SOPS_AGE_KEY_FILE}"
    echo "NOTE: Update workloads/*/overlays/*/.sops.yaml with the public key above and re-encrypt secret.enc.yaml files before pushing."
  fi
}

load_image_into_kind() {
  local image="$1"
  if kind load docker-image "${image}" --name "${CLUSTER_NAME}" 2>/dev/null; then
    return 0
  fi
  echo "kind load failed (containerd snapshotter mismatch); importing via ctr..."
  for node in $(kind get nodes --name "${CLUSTER_NAME}"); do
    docker save "${image}" | docker exec -i "${node}" ctr --namespace=k8s.io images import - >/dev/null
  done
}

build_and_load_images() {
  for tag in v1 v2 v2-bad; do
    echo "Building demo-app:${tag}..."
    docker build --build-arg "APP_VERSION=${tag}" -t "demo-app:${tag}" app/
    echo "Loading demo-app:${tag} into kind cluster ${CLUSTER_NAME}..."
    load_image_into_kind "demo-app:${tag}"
  done
}

install_cli
ensure_age_key

echo "Provisioning Layer-0 infrastructure with Terraform..."
terraform -chdir=terraform/stacks/platform init
terraform -chdir=terraform/stacks/platform apply -auto-approve \
  -var-file=../../envs/local/terraform.tfvars \
  -var="repo_url=${REPO_URL}"

build_and_load_images

echo "Waiting for ArgoCD server..."
kubectl -n argocd rollout status deployment/argocd-server --timeout=300s

ADMIN_PASS=$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)

cat <<EOF

Bootstrap complete!
- ArgoCD UI:     make ui  (Username: admin, Password: ${ADMIN_PASS})
- Cluster state: make status
- Dev endpoint:  make demo-dev
- Prod endpoint: make demo-prod
- Drift demo:    make demo-drift
- Traffic loop:  make demo-traffic
- Tear down:     make destroy
EOF
