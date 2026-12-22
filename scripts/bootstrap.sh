#!/usr/bin/env bash
set -euo pipefail

export PATH="${HOME}/.local/bin:${PATH}"
mkdir -p "${HOME}/.local/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}/.."

CLUSTER_NAME="${CLUSTER_NAME:-gitops-platform}"
SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-${HOME}/.config/sops/age/keys.txt}"
REPO_URL="${1:-${REPO_URL:-$(git remote get-url origin 2>/dev/null || true)}}"

KIND_VERSION="v0.33.0"
SOPS_VERSION="v3.13.3"
AGE_VERSION="v1.4.0"
ROLLOUTS_VERSION="v1.11.0"

TMP_DIR="$(mktemp -d)"
cleanup() { rm -rf "${TMP_DIR}"; }
trap cleanup EXIT
trap 'echo "ERROR: bootstrap.sh failed at line ${LINENO}." >&2' ERR

die() { echo "ERROR: $*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command '$1' not found. Install it and re-run."
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *) die "Unsupported CPU architecture: $(uname -m)" ;;
  esac
}

download() {
  local url="$1" dest="$2"
  curl -fsSL --retry 3 --retry-delay 2 "${url}" -o "${dest}"
}

check_prereqs() {
  for cmd in git curl docker kubectl helm terraform; do
    require_cmd "${cmd}"
  done

  docker info >/dev/null 2>&1 || die "Docker daemon is not running or not reachable."

  [[ -n "${REPO_URL}" ]] || die "No Git remote found. Usage: ./bootstrap.sh https://github.com/<user>/ibss-platform.git"

  if [[ "${REPO_URL}" =~ ^git@github\.com:(.+)$ ]]; then
    REPO_URL="https://github.com/${BASH_REMATCH[1]}"
  fi

  if grep -q "YOUR_ORG/ibss-platform.git" infra/argocd-apps/*.yaml; then
    die "infra/argocd-apps/*.yaml still contains YOUR_ORG placeholder. Run: make set-repo REPO_URL=${REPO_URL}"
  fi
}

check_ports_if_new_cluster() {
  if command -v kind >/dev/null 2>&1 && kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
    return 0
  fi
  if command -v ss >/dev/null 2>&1; then
    for port in 80 443; do
      if ss -tln 2>/dev/null | grep -qE ":${port}[[:space:]]"; then
        die "Host port ${port} is already in use (stop k3s/Traefik or other service before creating kind cluster)."
      fi
    done
  fi
}

install_cli() {
  local arch
  arch="$(detect_arch)"

  if ! command -v kind >/dev/null 2>&1; then
    echo "Installing kind ${KIND_VERSION} (${arch})..."
    download "https://kind.sigs.k8s.io/dl/${KIND_VERSION}/kind-linux-${arch}" "${HOME}/.local/bin/kind"
    chmod +x "${HOME}/.local/bin/kind"
  fi

  if ! command -v sops >/dev/null 2>&1; then
    echo "Installing sops ${SOPS_VERSION} (${arch})..."
    download "https://github.com/getsops/sops/releases/download/${SOPS_VERSION}/sops-${SOPS_VERSION}.linux.${arch}" "${HOME}/.local/bin/sops"
    chmod +x "${HOME}/.local/bin/sops"
  fi

  if ! command -v age-keygen >/dev/null 2>&1; then
    echo "Installing age ${AGE_VERSION} (${arch})..."
    download "https://github.com/FiloSottile/age/releases/download/${AGE_VERSION}/age-${AGE_VERSION}-linux-${arch}.tar.gz" "${TMP_DIR}/age.tar.gz"
    tar -xzf "${TMP_DIR}/age.tar.gz" -C "${TMP_DIR}"
    mv "${TMP_DIR}/age/age" "${TMP_DIR}/age/age-keygen" "${HOME}/.local/bin/"
  fi

  if ! command -v kubectl-argo-rollouts >/dev/null 2>&1; then
    echo "Installing kubectl-argo-rollouts ${ROLLOUTS_VERSION} (${arch})..."
    download "https://github.com/argoproj/argo-rollouts/releases/download/${ROLLOUTS_VERSION}/kubectl-argo-rollouts-linux-${arch}" "${HOME}/.local/bin/kubectl-argo-rollouts"
    chmod +x "${HOME}/.local/bin/kubectl-argo-rollouts"
  fi
}

ensure_age_key() {
  mkdir -p "$(dirname "${SOPS_AGE_KEY_FILE}")"
  if [[ ! -f "${SOPS_AGE_KEY_FILE}" ]]; then
    echo "Generating age key at ${SOPS_AGE_KEY_FILE}..."
    # age >= 1.3 defaults to post-quantum keys (age1pq...), which sops cannot use yet; ask for a classic X25519 key.
    if age-keygen --help 2>&1 | grep -q -- '-pq'; then
      age-keygen -pq=false -o "${SOPS_AGE_KEY_FILE}"
    else
      age-keygen -o "${SOPS_AGE_KEY_FILE}"
    fi
    echo "NOTE: Update workloads/apps/*/secrets/*/.sops.yaml with the public key above and re-encrypt secret.enc.yaml files before pushing."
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
  for tag in v1 v2 v3 v2-bad; do
    echo "Building demo-app:${tag}..."
    docker build --build-arg "APP_VERSION=${tag}" -t "demo-app:${tag}" app/
    echo "Loading demo-app:${tag} into kind cluster ${CLUSTER_NAME}..."
    load_image_into_kind "demo-app:${tag}"
  done
}

check_prereqs
install_cli
check_ports_if_new_cluster
ensure_age_key

echo "Provisioning Layer-0 infrastructure with Terraform..."
terraform -chdir=terraform/stacks/platform init
terraform -chdir=terraform/stacks/platform apply -auto-approve \
  -var-file=../../envs/local/terraform.tfvars \
  -var="cluster_name=${CLUSTER_NAME}" \
  -var="repo_url=${REPO_URL}" \
  -var="sops_age_key_file=${SOPS_AGE_KEY_FILE}"

build_and_load_images

echo "Waiting for ArgoCD server..."
kubectl -n argocd rollout status deployment/argocd-server --timeout=300s

ADMIN_PASS="$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>/dev/null | base64 -d || true)"
[[ -n "${ADMIN_PASS}" ]] || ADMIN_PASS="(already rotated or removed)"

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
