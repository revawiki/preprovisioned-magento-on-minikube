#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

NAMESPACE="${MAGENTO_NAMESPACE:-magento}"

if [ ! -f .env.kube ]; then
  echo "Missing .env.kube — copy .env.kube.example, fill in real passwords, then re-run." >&2
  exit 1
fi

echo "==> Creating namespace $NAMESPACE (if it doesn't already exist)"
kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

echo "==> Re-creating magento-secrets from .env.kube"
kubectl delete secret magento-secrets -n "$NAMESPACE" --ignore-not-found
kubectl create secret generic magento-secrets -n "$NAMESPACE" --from-env-file=.env.kube

echo "==> Labeling/annotating namespace for Helm ownership"
kubectl label namespace "$NAMESPACE" app.kubernetes.io/managed-by=Helm --overwrite
kubectl annotate namespace "$NAMESPACE" \
  meta.helm.sh/release-name=magento \
  meta.helm.sh/release-namespace="$NAMESPACE" --overwrite

echo "==> Secrets ready in namespace $NAMESPACE"
