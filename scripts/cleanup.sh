#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${MAGENTO_NAMESPACE:-magento}"

echo "==> Uninstalling the magento Helm release"
helm uninstall magento -n "$NAMESPACE" || true

echo "==> Deleting namespace $NAMESPACE (this drops the PVCs — MariaDB/OpenSearch/media data is gone)"
kubectl delete namespace "$NAMESPACE" --ignore-not-found

if [ "${1:-}" = "--full" ]; then
  echo "==> --full passed: deleting the entire Minikube cluster"
  minikube delete
else
  echo "==> Minikube cluster left running. Pass --full to also run 'minikube delete'."
fi
