#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

NAMESPACE="${MAGENTO_NAMESPACE:-magento}"

if [ $# -lt 1 ]; then
  echo "Usage: $0 <your-domain>.ngrok-free.app" >&2
  echo "Reserve a free static domain first: https://dashboard.ngrok.com/domains" >&2
  exit 1
fi
DOMAIN="$1"

if [ -f .env.ngrok ]; then
  set -a
  source .env.ngrok
  set +a
fi

if [ -n "${NGROK_AUTHTOKEN:-}" ]; then
  echo "==> Writing ngrok authtoken from .env.ngrok into ngrok's own config (ngrok.yml)"
  ngrok config add-authtoken "$NGROK_AUTHTOKEN"
else
  echo "==> No NGROK_AUTHTOKEN in .env.ngrok — assuming 'ngrok config add-authtoken' was already run manually"
fi

echo "==> Pointing the release at $DOMAIN over HTTPS"
helm upgrade magento charts/magento -n "$NAMESPACE" \
  --set magento.hostname="$DOMAIN" \
  --set magento.useHttps=true \
  --wait

echo "==> helm upgrade re-ran the setup Job, which re-points Magento's stored base URL"
echo "    at the new hostname via setup:store-config:set — no data loss, no reinstall."

echo "==> Starting minikube tunnel in the background (needs admin/elevated rights — run"
echo "    this script itself from an elevated terminal)"
minikube tunnel > /tmp/minikube-tunnel.log 2>&1 &
TUNNEL_PID=$!

cleanup() {
  echo
  echo "==> Stopping minikube tunnel (pid $TUNNEL_PID)"
  kill "$TUNNEL_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

sleep 5

echo "==> Starting ngrok tunnel (foreground — Ctrl-C stops both tunnels)"
echo "    ngrok terminates TLS publicly and sets X-Forwarded-Proto: https; the ingress"
echo "    trusts that header (use-forwarded-headers, enabled by"
echo "    scripts/01-start-minikube.sh) and Apache maps it to HTTPS=on, so Magento"
echo "    generates https:// URLs and redirects http -> https correctly end-to-end."
ngrok http --url="https://$DOMAIN" 80
