#!/usr/bin/env bash
set -euo pipefail

echo "==> Starting Minikube"
minikube start --driver=docker --cpus=4 --memory=6000mb --kubernetes-version=stable

echo "==> Enabling addons"
minikube addons enable ingress
minikube addons enable metrics-server

echo "==> Waiting for the ingress controller before patching its config"
kubectl wait --for=condition=Available deployment/ingress-nginx-controller -n ingress-nginx --timeout=120s

echo "==> Trusting X-Forwarded-Proto from the tunnel chain (ngrok terminates TLS"
echo "    publicly; without this the ingress overwrites that header with its own"
echo "    plain-HTTP connection scheme, and Magento redirect-loops behind HTTPS)"
kubectl patch configmap -n ingress-nginx ingress-nginx-controller --type merge \
  -p '{"data":{"use-forwarded-headers":"true"}}'
kubectl rollout restart deployment -n ingress-nginx ingress-nginx-controller
kubectl rollout status deployment -n ingress-nginx ingress-nginx-controller --timeout=60s

echo "==> Raising vm.max_map_count for OpenSearch (host-kernel-global, does not persist across host/VM reboot)"
minikube ssh -- sudo sysctl -w vm.max_map_count=262144

echo "==> Minikube ready"
kubectl get nodes
