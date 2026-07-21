FROM composer:2 AS composer

FROM php:8.3-apache AS base

RUN apt-get update && apt-get install -y --no-install-recommends \
        git unzip libicu-dev libxml2-dev libzip-dev libpng-dev libjpeg62-turbo-dev \
        libfreetype6-dev libxslt1-dev libonig-dev default-mysql-client \
    && docker-php-ext-configure gd --with-freetype --with-jpeg \
    && docker-php-ext-install -j"$(nproc)" bcmath ftp intl pdo_mysql soap xsl zip gd sockets opcache \
    && pecl install redis && docker-php-ext-enable redis \
    && a2enmod rewrite headers expires \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

COPY --from=composer /usr/bin/composer /usr/bin/composer

RUN echo "memory_limit = 2G" > /usr/local/etc/php/conf.d/zz-magento-memory-limit.ini

RUN { \
      echo "error_reporting = E_ALL & ~E_DEPRECATED & ~E_STRICT"; \
      echo "log_errors = On"; \
      echo "display_errors = Off"; \
      echo "error_log = /dev/stderr"; \
    } > /usr/local/etc/php/conf.d/zz-magento-error-logging.ini

RUN usermod -u 1000 www-data && groupmod -g 1000 www-data \
    && sed -ri 's/^Listen 80/Listen 8080/' /etc/apache2/ports.conf \
    && sed -ri 's/<VirtualHost \*:80>/<VirtualHost *:8080>/' /etc/apache2/sites-available/000-default.conf \
    && sed -ri 's!DocumentRoot /var/www/html!DocumentRoot /var/www/html/pub!' /etc/apache2/sites-available/000-default.conf

RUN { \
      echo '<Directory /var/www/html/pub>'; \
      echo '  Options Indexes FollowSymLinks'; \
      echo '  AllowOverride All'; \
      echo '  Require all granted'; \
      echo '</Directory>'; \
      echo 'SetEnvIf X-Forwarded-Proto https HTTPS=on'; \
    } > /etc/apache2/conf-available/magento.conf \
    && a2enconf magento

WORKDIR /var/www/html

RUN --mount=type=secret,id=magento_public_key \
    --mount=type=secret,id=magento_private_key \
    composer config -g http-basic.repo.magento.com \
      "$(cat /run/secrets/magento_public_key)" "$(cat /run/secrets/magento_private_key)" \
    && composer create-project --no-interaction --repository-url=https://repo.magento.com/ \
      magento/project-community-edition=2.4.9 . \
    && composer config http-basic.repo.magento.com \
      "$(cat /run/secrets/magento_public_key)" "$(cat /run/secrets/magento_private_key)" \
    && php bin/magento sampledata:deploy -n \
    && composer clear-cache \
    && { rm -f /root/.composer/auth.json /var/www/.composer/auth.json auth.json 2>/dev/null || true; }

COPY health_check.php pub/health_check.php
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh \
    && mkdir -p /bitnami/magento-data \
    && chown -R www-data:www-data /var/www/html /bitnami/magento-data

USER www-data
EXPOSE 8080
ENTRYPOINT ["/entrypoint.sh"]
CMD ["serve"]
