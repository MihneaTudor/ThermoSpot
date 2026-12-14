set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/00-env.sh"

: "${RESOURCE_GROUP:?Set RESOURCE_GROUP in deploy/00-env.sh}"
: "${AKS_CLUSTER_NAME:?Set AKS_CLUSTER_NAME in deploy/00-env.sh}"
: "${K8S_NAMESPACE:?Set K8S_NAMESPACE in deploy/00-env.sh}"

bash "${SCRIPT_DIR}/aks-common.sh"

kubectl scale statefulset/thermospot-database --replicas=0 -n "$K8S_NAMESPACE"
kubectl scale deployment/thermospot-backend --replicas=0 -n "$K8S_NAMESPACE"
kubectl scale deployment/thermospot-frontend --replicas=0 -n "$K8S_NAMESPACE"

az aks stop --resource-group "$RESOURCE_GROUP" --name "$AKS_CLUSTER_NAME"