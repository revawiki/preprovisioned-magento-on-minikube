#!/usr/bin/env bash
set -euo pipefail

echo "==> Starting minikube tunnel (binds host ports 80/443 — needs admin/elevated rights)"
echo "==> Leave this running. Storefront: http://localhost/  Admin: http://localhost/<magento.admin.path>"
minikube tunnel
