#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
ENV_FILE="${REPO_ROOT}/.env"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Environment file not found. Copy .env_example to .env and set its values." >&2
  exit 1
fi

set -a
source "$ENV_FILE"
set +a

for command in az docker kubectl; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Required command not found: $command" >&2
    exit 1
  fi
done

: "${ACR_NAME:?Set ACR_NAME in .env}"
: "${IMAGE_TAG:?Set IMAGE_TAG in .env}"
: "${K8S_NAMESPACE:?Set K8S_NAMESPACE in .env}"
: "${AZURE_SUBSCRIPTION_ID:?Set AZURE_SUBSCRIPTION_ID in .env}"

: "${MYSQL_DATABASE:?Set MYSQL_DATABASE in .env}"
: "${MYSQL_USER:?Set MYSQL_USER in .env}"
: "${MYSQL_PASSWORD:?Set MYSQL_PASSWORD in .env}"
: "${MYSQL_ROOT_PASSWORD:?Set MYSQL_ROOT_PASSWORD in .env}"
: "${TLS_CERT_FILE:?Set TLS_CERT_FILE in .env}"
: "${TLS_KEY_FILE:?Set TLS_KEY_FILE in .env}"
: "${GATEWAY_SECRET:?Set GATEWAY_SECRET in .env}"
: "${SECRET_KEY:?Set SECRET_KEY in .env; generate it with: openssl rand -hex 32}"


K8S_DIR="${SCRIPT_DIR}/k8s"
DB_MANIFEST="${K8S_DIR}/db-k8s.yaml"
FRONT_MANIFEST="${K8S_DIR}/front-k8s.yaml"
BACK_MANIFEST="${K8S_DIR}/back-k8s.yaml"
GATEWAY_MANIFEST="${K8S_DIR}/gateway-k8s.yaml"

DB_SECRET_NAME="thermospot-db-secret"
GATEWAY_SECRET_NAME="thermospot-gateway-secret"
TLS_SECRET_NAME="thermospot-tls"
BACKEND_SECRET_NAME="thermospot-backend-secret"

az account set --subscription "$AZURE_SUBSCRIPTION_ID"
AKS_POWER_STATE=$(az aks show \
  --resource-group "$RESOURCE_GROUP" \
  --name "$AKS_CLUSTER_NAME" \
  --query powerState.code \
  --output tsv)
case "$AKS_POWER_STATE" in
  Running)
    echo "AKS cluster is already running. Only deploying applications."
    ;;
  Stopped)
    az aks start --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER_NAME"
    ;;
  *)
    echo "Unexpected AKS power state: ${AKS_POWER_STATE:-empty}. Expected Running or Stopped." >&2
    exit 1
    ;;
esac
bash "${SCRIPT_DIR}/aks-common.sh"

if [[ ! -f "$DB_MANIFEST" || ! -f "${REPO_ROOT}/database/Dockerfile" ]]; then
  echo "The Kubernetes DB_MANIFEST or database Dockerfile is missing." >&2
  exit 1
fi

kubectl create namespace "$K8S_NAMESPACE" \
  --dry-run=client -o yaml | kubectl apply -f -

BACKEND_SECRET_ENV_FILE="$(mktemp)"
trap 'rm -f "$BACKEND_SECRET_ENV_FILE"' EXIT
printf 'SECRET_KEY=%s\n' "$SECRET_KEY" > "$BACKEND_SECRET_ENV_FILE"
kubectl create secret generic "$BACKEND_SECRET_NAME" \
  --namespace "$K8S_NAMESPACE" \
  --from-env-file="$BACKEND_SECRET_ENV_FILE" \
  --dry-run=client -o yaml |
  kubectl apply -f -
rm -f "$BACKEND_SECRET_ENV_FILE"
trap - EXIT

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

GATEWAY_SECRET_RESULT=$(kubectl get secret "$GATEWAY_SECRET_NAME" \
  --namespace "$K8S_NAMESPACE" --ignore-not-found -o name)
if [[ -z "$GATEWAY_SECRET_RESULT" ]]; then
  SECRET_ENV_FILE="$(mktemp)"
  trap 'rm -f "$SECRET_ENV_FILE"' EXIT
  printf 'GATEWAY_SECRET=%s\n' "$GATEWAY_SECRET" > "$SECRET_ENV_FILE"
  kubectl create secret generic "$GATEWAY_SECRET_NAME" \
    --namespace "$K8S_NAMESPACE" \
    --from-env-file="$SECRET_ENV_FILE" \
    --dry-run=client -o yaml |
    kubectl apply -f -
  rm -f "$SECRET_ENV_FILE"
  trap - EXIT
fi

TLS_CERT_PATH="$TLS_CERT_FILE"
TLS_KEY_PATH="$TLS_KEY_FILE"
if [[ "$TLS_CERT_PATH" != /* ]]; then
  TLS_CERT_PATH="${REPO_ROOT}/${TLS_CERT_PATH}"
fi
if [[ "$TLS_KEY_PATH" != /* ]]; then
  TLS_KEY_PATH="${REPO_ROOT}/${TLS_KEY_PATH}"
fi
if [[ ! -f "$TLS_CERT_PATH" || ! -f "$TLS_KEY_PATH" ]]; then
  echo "TLS certificate or key file not found." >&2
  exit 1
fi

kubectl create secret tls "$TLS_SECRET_NAME" \
  --namespace "$K8S_NAMESPACE" \
  --cert="$TLS_CERT_PATH" \
  --key="$TLS_KEY_PATH" \
  --dry-run=client -o yaml |
  kubectl apply -f -

export ACR_LOGIN_SERVER
export IMAGE_TAG="${IMAGE_TAG}"
ACR_LOGIN_SERVER="$(az acr show -n "$ACR_NAME" --query loginServer -o tsv)"

DATABASE_IMAGE="${ACR_LOGIN_SERVER}/thermospot-database:${IMAGE_TAG}"
BACKEND_IMAGE="${ACR_LOGIN_SERVER}/thermospot-backend:${IMAGE_TAG}"
FRONTEND_IMAGE="${ACR_LOGIN_SERVER}/thermospot-frontend:${IMAGE_TAG}"

az acr login --name "$ACR_NAME"
docker compose -f "${REPO_ROOT}/docker-compose.yml" build database backend
docker compose -f "${REPO_ROOT}/docker-compose.yml" push database backend
docker build --target production --tag "$FRONTEND_IMAGE" "${REPO_ROOT}/frontend"
docker push "$FRONTEND_IMAGE"



sed "s|IMAGE_PLACEHOLDER|${DATABASE_IMAGE}|g" "$DB_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
sed "s|IMAGE_PLACEHOLDER|${BACKEND_IMAGE}|g" "$BACK_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
sed "s|IMAGE_PLACEHOLDER|${FRONTEND_IMAGE}|g" "$FRONT_MANIFEST" |
  kubectl apply --namespace "$K8S_NAMESPACE" -f -
kubectl apply --namespace "$K8S_NAMESPACE" -f "$GATEWAY_MANIFEST"

kubectl rollout restart deployment/thermospot-backend \
  --namespace "$K8S_NAMESPACE"
kubectl rollout status deployment/thermospot-backend \
  --namespace "$K8S_NAMESPACE" \
  --timeout=300s
kubectl rollout restart deployment/thermospot-frontend \
  --namespace "$K8S_NAMESPACE"
kubectl rollout status deployment/thermospot-frontend \
  --namespace "$K8S_NAMESPACE" \
  --timeout=300s
kubectl rollout status statefulset/thermospot-database \
  --namespace "$K8S_NAMESPACE" \
  --timeout=300s
