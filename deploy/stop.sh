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

: "${RESOURCE_GROUP:?Set RESOURCE_GROUP in .env}"
: "${AKS_CLUSTER_NAME:?Set AKS_CLUSTER_NAME in .env}"
: "${K8S_NAMESPACE:?Set K8S_NAMESPACE in .env}"

bash "${SCRIPT_DIR}/aks-common.sh"

kubectl scale statefulset/thermospot-database --replicas=0 -n "$K8S_NAMESPACE"
kubectl scale deployment/thermospot-backend --replicas=0 -n "$K8S_NAMESPACE"
kubectl scale deployment/thermospot-frontend --replicas=0 -n "$K8S_NAMESPACE"

az aks stop --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER_NAME"