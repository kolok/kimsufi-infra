#!/usr/bin/env bash
# Importe un export WordPress (base + wp-content) dans techilearned, sur le serveur.
# À lancer depuis le poste : les fichiers partent directement par SSH (rien
# n'est écrit sur le disque du serveur en dehors de la base et du volume).
#
# Usage :
#   techilearned/scripts/import.sh DUMP.sql[.gz] WP_CONTENT.tar.gz [ANCIENNE_URL NOUVELLE_URL]
#
# Exemples :
#   # Répétition sur techi-test (remplacement d'URL)
#   techilearned/scripts/import.sh dump.sql.gz wp-content.tar.gz https://techilearned.com https://techi-test.oudard.org
#   # Jour J (même domaine, pas de remplacement)
#   techilearned/scripts/import.sh dump.sql.gz wp-content.tar.gz
#
# L'archive wp-content peut contenir le dossier wp-content/ lui-même ou seulement
# son contenu (ex. : tar -czf wp-content.tar.gz -C /chemin/vers/wp-content .).
#
# ATTENTION : remplace entièrement la base et le volume wp-content actuels.
set -euo pipefail

# Surchargeables (tests en local).
REMOTE=${TECHI_REMOTE:-ssh deploy@ks}
DB_CONTAINER=${TECHI_DB_CONTAINER:-techilearned-db}
DB_NAME=${TECHI_DB_NAME:-techilearned}
DB_USER=${TECHI_DB_USER:-techilearned}
CONTENT_VOLUME=${TECHI_CONTENT_VOLUME:-techilearned_wp_content}

die() { echo "ERREUR : $*" >&2; exit 1; }
step() { echo; echo "==> $*"; }
# REMOTE est volontairement découpé en mots (ex. "ssh deploy@ks").
# shellcheck disable=SC2086
remote() { $REMOTE "$1"; }

[ $# -eq 2 ] || [ $# -eq 4 ] || die "usage : $0 DUMP.sql[.gz] WP_CONTENT.tar.gz [ANCIENNE_URL NOUVELLE_URL]"
DUMP=$1 CONTENT=$2 FROM=${3:-} TO=${4:-}
[ -f "$DUMP" ] || die "dump introuvable : $DUMP"
[ -f "$CONTENT" ] || die "archive introuvable : $CONTENT"
if [ -n "$FROM" ]; then
  [[ "$FROM" =~ ^https?://[^/]+$ && "$TO" =~ ^https?://[^/]+$ ]] \
    || die "URL attendues sous la forme https://domaine (sans / final)"
fi

WEB=${TECHI_WEB_CONTAINER:-$(remote "docker ps -q --filter label=service=techilearned --filter label=role=web | head -1")}
[ -n "$WEB" ] || die "conteneur WordPress introuvable : déployer techilearned d'abord (setup)"
wp() { remote "docker exec -u www-data $WEB wp $*"; }
mariadb_root() { remote "docker exec -i $DB_CONTAINER sh -c 'exec mariadb -uroot -p\"\$MARIADB_ROOT_PASSWORD\" $1'"; }

# Structure de l'archive : contenu direct, wp-content/... ou ./wp-content/...
# (|| true : head ferme le pipe, tar reçoit SIGPIPE, et pipefail ferait tout échouer)
# Les entrées ._* et __MACOSX (métadonnées macOS) sont ignorées.
first=$(tar -tzf "$CONTENT" | grep -Ev '^\./$|(^|/)\._|__MACOSX' | head -1 || true)
case "$first" in
  wp-content/*) strip=1 ;;
  ./wp-content/*) strip=2 ;;
  *) strip=0 ;;
esac

echo "Cible : $REMOTE — base $DB_NAME ($DB_CONTAINER), volume $CONTENT_VOLUME, WordPress $WEB"
[ -n "$FROM" ] && echo "Remplacement d'URL : $FROM → $TO"
if [ -z "${TECHI_YES:-}" ]; then
  read -r -p "La base et wp-content actuels seront ÉCRASÉS. Continuer ? [oui/N] " ok
  [ "$ok" = "oui" ] || die "annulé"
fi

step "1/5 Recréation de la base $DB_NAME"
# Les ` sont des guillemets SQL, pas des substitutions shell.
# shellcheck disable=SC2016
printf 'DROP DATABASE IF EXISTS `%s`; CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; GRANT ALL ON `%s`.* TO `%s`@`%%`;\n' \
  "$DB_NAME" "$DB_NAME" "$DB_NAME" "$DB_USER" | mariadb_root ""

step "2/5 Import du dump"
# - collation MySQL 8 inconnue de MariaDB → utf8mb4_unicode_520_ci
# - CREATE DATABASE / USE d'un dump --databases retirés (on importe dans $DB_NAME)
case "$DUMP" in
  *.gz) gunzip -c "$DUMP" ;;
  *) cat "$DUMP" ;;
esac | sed -e 's/utf8mb4_0900_ai_ci/utf8mb4_unicode_520_ci/g' \
           -e '/^CREATE DATABASE /d' -e '/^USE `/d' \
  | mariadb_root "$DB_NAME"

step "3/5 Import de wp-content (propriétaire www-data, uid 33)"
# Une archive faite sur macOS contient des fichiers AppleDouble (._fichier.php) :
# WordPress exécuterait ceux de mu-plugins. On les supprime après extraction.
remote "docker run --rm -i -v $CONTENT_VOLUME:/dst alpine:3 sh -c 'find /dst -mindepth 1 -delete && tar -xzf - -C /dst --strip-components=$strip && find /dst \\( -name \"._*\" -o -name .DS_Store -o -name __MACOSX \\) -prune -exec rm -rf {} + && chown -R 33:33 /dst'" < "$CONTENT"

step "4/5 Vérification"
wp core is-installed \
  || die "WordPress ne démarre pas ou ne trouve pas ses tables : lire l'erreur ci-dessus (préfixe TECHI_TABLE_PREFIX, wp-config, extension en erreur)"

if [ -n "$FROM" ]; then
  step "5/5 Remplacement d'URL ($FROM → $TO)"
  host=${FROM#*://}
  host=${host#www.}
  for old in "https://www.$host" "http://www.$host" "https://$host" "http://$host"; do
    wp search-replace "'$old'" "'$TO'" --all-tables-with-prefix --skip-columns=guid --report-changed-only
  done
else
  step "5/5 Pas de remplacement d'URL"
fi

wp core update-db
wp cache flush
wp rewrite flush

echo
echo "siteurl : $(wp option get siteurl)"
echo "home    : $(wp option get home)"
echo "Import terminé."
