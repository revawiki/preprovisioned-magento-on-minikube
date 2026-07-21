#!/bin/bash
set -euo pipefail

MAGENTO_ROOT=/var/www/html
DATA_ROOT=/bitnami/magento-data
MARKER="$DATA_ROOT/.magento-installed"

link_shared_dirs() {
  mkdir -p "$DATA_ROOT"/media "$DATA_ROOT"/var "$DATA_ROOT"/static "$DATA_ROOT"/etc "$MAGENTO_ROOT"/generated

  if [ -d "$MAGENTO_ROOT/pub/media" ] && [ ! -L "$MAGENTO_ROOT/pub/media" ]; then
    cp -rn "$MAGENTO_ROOT/pub/media/." "$DATA_ROOT/media/" 2>/dev/null || true
  fi
  if [ -d "$MAGENTO_ROOT/pub/static" ] && [ ! -L "$MAGENTO_ROOT/pub/static" ]; then
    cp -rn "$MAGENTO_ROOT/pub/static/." "$DATA_ROOT/static/" 2>/dev/null || true
  fi

  rm -rf "$MAGENTO_ROOT/pub/media" "$MAGENTO_ROOT/var" "$MAGENTO_ROOT/pub/static"
  ln -sfn "$DATA_ROOT/media" "$MAGENTO_ROOT/pub/media"
  ln -sfn "$DATA_ROOT/var" "$MAGENTO_ROOT/var"
  ln -sfn "$DATA_ROOT/static" "$MAGENTO_ROOT/pub/static"

  for f in env.php config.php; do
    if [ -f "$MAGENTO_ROOT/app/etc/$f" ] && [ ! -L "$MAGENTO_ROOT/app/etc/$f" ] && [ ! -f "$DATA_ROOT/etc/$f" ]; then
      cp "$MAGENTO_ROOT/app/etc/$f" "$DATA_ROOT/etc/$f"
    fi
    rm -f "$MAGENTO_ROOT/app/etc/$f"
    ln -sfn "$DATA_ROOT/etc/$f" "$MAGENTO_ROOT/app/etc/$f"
  done
}

run_install() {
  local scheme="http"
  [ "${MAGENTO_USE_HTTPS:-0}" = "1" ] && scheme="https"
  local base_url="${scheme}://${MAGENTO_HOST}/"
  php bin/magento setup:install \
    --base-url="$base_url" \
    --db-host="${DB_HOST}:${DB_PORT}" --db-name="${DB_NAME}" --db-user="${DB_USER}" --db-password="${DB_PASSWORD}" \
    --admin-firstname="${MAGENTO_ADMIN_FIRSTNAME}" --admin-lastname="${MAGENTO_ADMIN_LASTNAME}" \
    --admin-email="${MAGENTO_ADMIN_EMAIL}" --admin-user="${MAGENTO_ADMIN_USERNAME}" --admin-password="${MAGENTO_ADMIN_PASSWORD}" \
    --backend-frontname="${MAGENTO_ADMIN_PATH}" \
    --search-engine=opensearch \
    --opensearch-host="${SEARCH_HOST}" --opensearch-port="${SEARCH_PORT}" \
    --opensearch-index-prefix="${SEARCH_INDEX_PREFIX}" --opensearch-timeout="${SEARCH_TIMEOUT}" \
    --cache-backend=valkey \
    --cache-backend-valkey-server="${VALKEY_HOST}" --cache-backend-valkey-port="${VALKEY_PORT}" \
    --cache-backend-valkey-db=0 --cache-backend-valkey-password="${VALKEY_PASSWORD}" \
    --page-cache=valkey \
    --page-cache-valkey-server="${VALKEY_HOST}" --page-cache-valkey-port="${VALKEY_PORT}" \
    --page-cache-valkey-db=1 --page-cache-valkey-password="${VALKEY_PASSWORD}" \
    --session-save=redis \
    --session-save-redis-host="${VALKEY_HOST}" --session-save-redis-port="${VALKEY_PORT}" \
    --session-save-redis-db=2 --session-save-redis-password="${VALKEY_PASSWORD}" \
    --use-rewrites=1 --use-secure="${MAGENTO_USE_HTTPS}" --use-secure-admin="${MAGENTO_USE_HTTPS}" \
    --language="${MAGENTO_LANGUAGE}" --currency="${MAGENTO_CURRENCY}" --timezone="${MAGENTO_TIMEZONE}" \
    --cleanup-database -n
  touch "$MARKER"
}

run_upgrade() {
  local scheme="http"
  [ "${MAGENTO_USE_HTTPS:-0}" = "1" ] && scheme="https"
  local base_url="${scheme}://${MAGENTO_HOST}/"
  php bin/magento setup:upgrade --keep-generated
  if [ "${MAGENTO_USE_HTTPS:-0}" = "1" ]; then
    php bin/magento setup:store-config:set --base-url="$base_url" --base-url-secure="$base_url" -n
  else
    php bin/magento setup:store-config:set --base-url="$base_url" -n
  fi
}

case "${1:-serve}" in
  install)
    link_shared_dirs
    php bin/magento module:enable --all -n
    if [ -f "$MARKER" ]; then
      run_upgrade
    else
      run_install
    fi
    php bin/magento module:disable Magento_AdminAdobeImsTwoFactorAuth Magento_TwoFactorAuth -n || true
    php bin/magento deploy:mode:set "${MAGENTO_MODE}" -n || true
    php bin/magento setup:static-content:deploy -f "${MAGENTO_LANGUAGE}"
    php bin/magento indexer:reindex
    php bin/magento cache:flush
    ;;

  wait-for-install)
    link_shared_dirs
    until [ -f "$MARKER" ]; do sleep 5; done
    ;;

  serve)
    link_shared_dirs
    exec apache2-foreground
    ;;

  cron)
    link_shared_dirs
    while true; do
      php bin/magento cron:run 2>&1 || true
      sleep 60
    done
    ;;

  *)
    exec "$@"
    ;;
esac
