#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

NAMESPACE="${MAGENTO_NAMESPACE:-magento}"

echo "==> Updating chart dependencies"
helm dependency update charts/magento

echo "==> Installing/upgrading the magento release in namespace $NAMESPACE"
helm upgrade --install magento charts/magento -n "$NAMESPACE" --wait --timeout 15m

echo "==> Deployed. Current state:"
kubectl get pods,svc,ingress,pvc -n "$NAMESPACE"

echo
echo "First install runs the setup Job (setup:install, static content deploy, reindex)"
echo "before any web pod is allowed to start serving — see docker/magento/entrypoint.sh."
LATEST_JOB="$(kubectl get jobs -n "$NAMESPACE" -l app.kubernetes.io/component=setup -o jsonpath='{.items[-1:].metadata.name}')"
if [ -n "$LATEST_JOB" ]; then
  echo "Tail it with: kubectl logs -n $NAMESPACE -f job/$LATEST_JOB"
fi
