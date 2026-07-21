#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

if [ ! -f .env.build ]; then
  echo "Missing .env.build — copy .env.build.example, fill in your Magento Marketplace keys, then re-run." >&2
  exit 1
fi

IMAGE="${MAGENTO_IMAGE:-ragsfire/magento-minikube:latest}"

echo "==> Pointing Docker CLI at Minikube's daemon"
eval "$(minikube docker-env)"

echo "==> Building $IMAGE (composer create-project + sampledata:deploy — this takes a while)"
set -a
source .env.build
set +a

DOCKER_BUILDKIT=1 docker build \
  --secret id=magento_public_key,env=MAGENTO_PUBLIC_KEY \
  --secret id=magento_private_key,env=MAGENTO_PRIVATE_KEY \
  -t "$IMAGE" \
  docker/magento

echo "==> Built $IMAGE inside Minikube's Docker daemon — no registry push needed for local use"
