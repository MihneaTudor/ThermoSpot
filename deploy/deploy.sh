#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/00-env.sh"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Environment file not found, please make your own by copying the .env.example file." >&2
  exit 1
fi

source "$ENV_FILE"

for command in az docker kubectl; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Required command not found: $command" >&2
    exit 1
  fi
done

: "${ACR_NAME:?Set ACR_NAME in deploy/00-env.sh}"
: "${IMAGE_TAG:?Set IMAGE_TAG in deploy/00-env.sh}"
: "${K8S_NAMESPACE:?Set K8S_NAMESPACE in deploy/00-env.sh}"

: "${MYSQL_DATABASE:?Set MYSQL_DATABASE in .env}"
: "${MYSQL_USER:?Set MYSQL_USER in .env}"
: "${MYSQL_PASSWORD:?Set MYSQL_PASSWORD in .env}"
: "${MYSQL_ROOT_PASSWORD:?Set MYSQL_ROOT_PASSWORD in .env}"


K8S_DIR="${SCRIPT_DIR}/k8s"
DB_MANIFEST="${K8S_DIR}/db-k8s.yaml"
FRONT_MANIFEST="${K8S_DIR}/front-k8s.yaml"
BACK_MANIFEST="${K8S_DIR}/back-k8s.yaml"
GATEWAY_MANIFEST="${K8S_DIR}/gateway-k8s.yaml"
DB_SECRET_NAME="thermospot-db-secret"

bash "${SCRIPT_DIR}/aks-common.sh"

az aks start --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER_NAME"

if [[ ! -f "$DB_MANIFEST" || ! -f "${REPO_ROOT}/database/Dockerfile" ]]; then
  echo "The Kubernetes DB_MANIFEST or database Dockerfile is missing." >&2
  exit 1
fi

kubectl create namespace "$K8S_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

DB_SECRET=$(kubectl get secret "$DB_SECRET_NAME" \
  --namespace "$K8S_NAMESPACE" --ignore-not-found -o name)
if [[ -z "$DB_SECRET" ]]; then
  SECRET_ENV_FILE="$(mktemp)"
  trap 'rm -f "$SECRET_ENV_FILE"' EXIT
  printf 'MYSQL_DATABASE=%s\nMYSQL_USER=%s\nMYSQL_PASSWORD=%s\nMYSQL_ROOT_PASSWORD=%s\n' \
    "$MYSQL_DATABASE" "$MYSQL_USER" "$MYSQL_PASSWORD" "$MYSQL_ROOT_PASSWORD" \
    > "$SECRET_ENV_FILE"
  kubectl create secret generic "$DB_SECRET_NAME" \
    --namespace "$K8S_NAMESPACE" \
    --from-env-file="$SECRET_ENV_FILE" \
    --dry-run=client -o yaml |
    kubectl apply -f -
  rm -f "$SECRET_ENV_FILE"
  trap - EXIT
fi

export ACR_LOGIN_SERVER
export IMAGE_TAG="${IMAGE_TAG}"
ACR_LOGIN_SERVER="$(az acr show -n "$ACR_NAME" --query loginServer -o tsv)"

DATABASE_IMAGE="${ACR_LOGIN_SERVER}/thermospot-database:${IMAGE_TAG}"
BACKEND_IMAGE="${ACR_LOGIN_SERVER}/thermospot-backend:${IMAGE_TAG}"
FRONTEND_IMAGE="${ACR_LOGIN_SERVER}/thermospot-frontend:${IMAGE_TAG}"

az acr login --name "$ACR_NAME"
docker compose -f "${REPO_ROOT}/docker-compose.yml" build
docker compose -f "${REPO_ROOT}/docker-compose.yml" push



sed "s|IMAGE_PLACEHOLDER|${DATABASE_IMAGE}|g" "$DB_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
sed "s|IMAGE_PLACEHOLDER|${BACKEND_IMAGE}|g" "$BACK_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
sed "s|IMAGE_PLACEHOLDER|${FRONTEND_IMAGE}|g" "$FRONT_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
kubectl apply --namespace "$K8S_NAMESPACE" -f "$GATEWAY_MANIFEST"

kubectl rollout status statefulset/thermospot-database \
  --namespace "$K8S_NAMESPACE" \
  --timeout=300s
