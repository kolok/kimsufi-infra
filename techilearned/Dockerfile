# Image WordPress de techilearned.com : l'image officielle + WP-CLI + réglages PHP.
# Construite et poussée par Kamal (qui ajoute le label `service`).
# Le cœur de WordPress est fourni par l'image : on change de version en changeant
# ce tag (les mises à jour automatiques du cœur sont désactivées dans deploy.yml).
FROM wordpress:7.2-php8.3-apache

# WP-CLI (absent de l'image wordpress) : docker exec -u www-data <conteneur> wp ...
COPY --from=wordpress:cli-3.0.1-php8.3 /usr/local/bin/wp /usr/local/bin/wp

COPY php.ini /usr/local/etc/php/conf.d/zz-techilearned.ini
