# kimsufi-infra

Infrastructure du serveur Kimsufi `ks.oudard.org` : système, Docker, utilisateurs, SSH et pare-feu, décrits avec Ansible et appliqués par GitHub Actions. Le plan complet, avec les briques suivantes (Garage, sauvegardes, mydoc, techilearned, monitoring), est dans [PLAN.md](PLAN.md).

Ce document décrit comment **installer** le serveur et comment le **réinstaller**. Aucun secret n'est versionné : ils sont tous dans l'environnement GitHub `production`.

## Le serveur

| Élément | Valeur |
| --- | --- |
| IP | `54.39.105.226` |
| Nom d'hôte | `ks.oudard.org` |
| Système | Ubuntu 26.04 LTS, amd64 |
| Disques | 2 NVMe en RAID 1 logiciel : `/boot` 1 Gio, `/` sur le reste, swap OVH 2 × 512 Mio |

## Utilisateurs et clés SSH

| Utilisateur | Rôle | Clés autorisées |
| --- | --- | --- |
| `ubuntu` | créé par OVH, utilisé **uniquement** par le bootstrap, puis interdit par SSH | perso |
| `ops` | administration, sudo sans mot de passe, utilisé par Ansible | perso, CI |
| `deploy` | groupe `docker`, sans sudo, utilisé par Kamal | perso, CI |
| `backup-sync` | pas de shell : seulement un tunnel vers Garage (`127.0.0.1:3900`) | perso |

| Clé | Fichier sur le poste | Usage |
| --- | --- | --- |
| perso | `~/.ssh/id_ed25519_kimsufi` (avec phrase de passe) | installation OVH, accès admin, synchro des sauvegardes |
| CI | `~/.ssh/id_ed25519_kimsufi_ci` (sans phrase de passe) | GitHub Actions |

Les clés **publiques** sont dans [ansible/group_vars/all.yml](ansible/group_vars/all.yml). Les clés privées ne quittent jamais le poste, sauf la clé CI, qui est copiée dans le secret `DEPLOY_SSH_KEY`.

## Ce qu'il faut sur le poste

```bash
brew install ansible ansible-lint
```

Dans `~/.ssh/config` :

```ssh-config
Host ks
  HostName 54.39.105.226
  IdentityFile ~/.ssh/id_ed25519_kimsufi
  IdentitiesOnly yes
  AddKeysToAgent yes
  UseKeychain yes
```

## Environnement GitHub `production`

Dans Settings, puis Environments, `production`. Ne créer que ce dont la brique en cours a besoin : un rôle dont les secrets sont absents ne s'active pas.

| Nom | Type | Contenu | Brique |
| --- | --- | --- | --- |
| `SERVER_IP` | variable | `54.39.105.226` | 1 |
| `DEPLOY_SSH_KEY` | secret | contenu complet de `~/.ssh/id_ed25519_kimsufi_ci`, lignes `BEGIN` et `END` comprises | 1 |
| `SSH_KNOWN_HOSTS` | secret | clés d'hôte du serveur (voir [Empreinte du serveur](#empreinte-du-serveur)) | 1 |
| `GARAGE_RPC_SECRET` | secret | `openssl rand -hex 32` | 2 |
| `GARAGE_ADMIN_TOKEN` | secret | `openssl rand -hex 32` | 2 |
| `MYDOC_DB_PASSWORD` | secret | `openssl rand -hex 32` (il va dans une URL de connexion) | 4 |
| `MYDOC_BETTER_AUTH_SECRET` | secret | `openssl rand -base64 32` | 4 |
| `MYDOC_PROCONNECT_CLIENT_ID`, `MYDOC_PROCONNECT_CLIENT_SECRET` | secrets | facultatifs : absents, le bouton ProConnect est masqué | 4 |
| `COSQUA_DB_PASSWORD` | secret | `openssl rand -hex 32` (il va dans une URL de connexion) | 4 bis |
| `COSQUA_AUTH_SECRET` | secret | `openssl rand -base64 32` | 4 bis |
| `COSQUA_ENCRYPTION_KEY` | secret | `openssl rand -base64 32`. **Ne jamais le changer** : les clés API des providers IA deviennent illisibles. | 4 bis |
| `COSQUA_GITHUB_ID`, `COSQUA_GITHUB_SECRET`, `COSQUA_SMTP_HOST`, `COSQUA_SMTP_USER`, `COSQUA_SMTP_PASSWORD` | secrets | facultatifs : sans GitHub, le bouton est masqué ; sans SMTP, les liens de réinitialisation ne vont que dans les logs | 4 bis |
| `QUIZZ_DB_PASSWORD` | secret | `openssl rand -hex 32` (il va dans une URL de connexion) | 4 ter |
| `TECHI_DB_PASSWORD`, `TECHI_DB_ROOT_PASSWORD` | secrets | `openssl rand -hex 32` chacun | 5 |
| `TECHI_WP_SALT_SEED` | secret | `openssl rand -hex 32`. Les 8 clés et salts de WordPress en sont dérivés. Le changer déconnecte tout le monde. | 5 |
| `TECHI_TABLE_PREFIX` | secret | préfixe des tables du site d'origine (`$table_prefix`, souvent `wp_`) | 5 |
| `RESTIC_PASSWORD`, `GARAGE_BACKUP_KEY_ID`, `GARAGE_BACKUP_KEY_SECRET`, `BACKUP_HEALTHCHECK_URL` | secrets | voir PLAN.md, phase 6 | 3 |
| `BESZEL_USER_EMAIL`, `BESZEL_USER_PASSWORD` | secrets | compte admin de Beszel, créé au premier démarrage du hub | 6 |
| `BESZEL_AGENT_TOKEN` | secret | `openssl rand -hex 32`. Identifie l'agent auprès du hub ; le changer oblige à supprimer le système `ks` dans Beszel avant un `reboot` de l'agent. | 6 |
| `DOZZLE_PASSWORD` | secret | mot de passe de l'utilisateur `admin` de Dozzle, haché par la CI au démarrage | 6 |

Dans les dépôts **kolok/mydoc**, **kolok/cosqua** et **kolok/quizz** : le secret `INFRA_DISPATCH_TOKEN`, qui permet à leur workflow Release de déclencher le déploiement ici. Voir [Token de déploiement automatique](#token-de-déploiement-automatique-infra_dispatch_token).

### Token de déploiement automatique (`INFRA_DISPATCH_TOKEN`)

Le workflow Release de chaque appli appelle `POST repos/kolok/kimsufi-infra/dispatches` (événements `deploy-mydoc`, `deploy-cosqua`, `deploy-quizz`), ce qui lance le workflow de déploiement correspondant ici. Sans ce secret, l'image est publiée mais rien n'est déployé.

**À faire seulement après le premier déploiement manuel avec `setup` coché.** Les déploiements automatiques font un `kamal deploy` sans `setup`, qui ne démarre pas Postgres : avant le setup, ils échoueraient.

GitHub ne permet pas de relire un secret. Pour une nouvelle appli, soit on réutilise la valeur d'un token existant si elle est dans le gestionnaire de mots de passe, puisqu'il donne accès à `kimsufi-infra` et non à l'appli, soit on crée un token dédié. Le token dédié est préférable : on peut le révoquer sans toucher aux autres. Ne pas *régénérer* un token existant : l'ancienne valeur cesserait de marcher et les autres applis ne se déploieraient plus.

1. Créer un token fine-grained sur https://github.com/settings/personal-access-tokens/new (Settings, Developer settings, Personal access tokens, Fine-grained tokens) :
   - **Token name** : `<appli> → kimsufi-infra (deploy)` ;
   - **Expiration** : 1 an par exemple, **avec un rappel dans l'agenda** ;
   - **Resource owner** : `kolok` ;
   - **Repository access** : *Only select repositories*, uniquement `kolok/kimsufi-infra` ;
   - **Repository permissions** : *Contents: Read and write*, la permission qu'exige l'API `dispatches`. *Metadata: Read* s'ajoute seule.

   Copier la valeur `github_pat_…`, qui ne s'affiche qu'une fois, et la ranger dans le gestionnaire de mots de passe.
2. L'enregistrer dans le dépôt de l'appli : `https://github.com/kolok/<appli>/settings/secrets/actions`, *New repository secret*, nom `INFRA_DISPATCH_TOKEN`. Ou depuis le poste, la valeur étant alors demandée sans passer par l'historique du shell :

   ```bash
   gh secret set INFRA_DISPATCH_TOKEN --repo kolok/<appli>
   ```

3. Vérifier en lançant une release à la main :

   ```bash
   gh workflow run release.yml --repo kolok/<appli>
   ```

   - Le log de l'étape *Trigger deployment* doit afficher `Deployment of <sha> requested.` S'il affiche `INFRA_DISPATCH_TOKEN not set`, le nom du secret est faux. Une erreur 403 ou 404 signifie que le token n'inclut pas `kimsufi-infra` ou qu'il lui manque *Contents: Read and write*.
   - Un run de déploiement doit ensuite apparaître ici : `gh run list --repo kolok/kimsufi-infra --workflow <workflow>`, avec `deploy-app.yml` pour mydoc, `cosqua.yml` ou `quizz.yml`.

À l'expiration, les releases continuent de publier l'image, mais le déploiement échoue à l'étape *Trigger deployment*. Créer alors un nouveau token et remplacer le secret (étapes 1 et 2).

---

## Installation

### 1. Installer le système (manager OVH)

| Champ | Valeur |
| --- | --- |
| Système | Ubuntu 26.04 LTS |
| Nom d'hôte | `ks.oudard.org` |
| Clé SSH | contenu de `~/.ssh/id_ed25519_kimsufi.pub` |
| Cloud-init Config Drive Metadata | vide |
| Script de post-installation | vide |
| Partitionnement | RAID 1, `/boot` 1 Gio, `/` sur tout le reste |

Tout le reste de la configuration est fait par Ansible, ce qui permet de réinstaller et d'obtenir le même résultat.

### 2. Vérifier l'accès

```bash
ssh ubuntu@ks
```

### 3. Empreinte du serveur

```bash
ssh-keyscan 54.39.105.226 2>/dev/null | sort > ~/kimsufi_known_hosts
ssh-keygen -lf ~/kimsufi_known_hosts | grep ED25519
```

Comparer avec l'empreinte affichée **sur le serveur**, dans la session `ubuntu` :

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Si les deux empreintes `SHA256:…` sont identiques, enregistrer le secret, puis supprimer le fichier :

```bash
gh secret set SSH_KNOWN_HOSTS --env production --repo kolok/kimsufi-infra < ~/kimsufi_known_hosts
rm ~/kimsufi_known_hosts
```

### 4. Bootstrap (seule étape jouée depuis le poste)

Ouvrir deux terminaux.

**Terminal A**, session de secours, à garder ouverte jusqu'à l'étape 6 :

```bash
ssh ubuntu@ks
```

**Terminal B** :

```bash
ssh-add --apple-use-keychain ~/.ssh/id_ed25519_kimsufi   # Ansible ne sait pas demander la phrase de passe
cd ansible
ansible-playbook bootstrap.yml -e ansible_user=ubuntu --diff
ssh ops@ks 'sudo -n true && echo SUDO_OK'
```

Le bootstrap crée seulement `ops` (sudo et clés). Il ne touche pas à SSH : en cas d'erreur, l'accès `ubuntu` reste disponible.

### 5. Configuration complète (CI)

Le workflow [server.yml](.github/workflows/server.yml) lance le lint, puis `site.yml --diff` en tant qu'`ops`. Il se déclenche :

- à chaque push sur `main` qui modifie `ansible/**` ;
- à la main, dans l'onglet Actions, avec « Run workflow ». On peut alors indiquer des tags (par exemple `base,docker`, ou `upgrade` pour une mise à niveau complète du système) et activer le mode simulation (`--check`).

`site.yml` installe les paquets, le swap, fail2ban, Docker et les utilisateurs `deploy` et `backup-sync`. Il durcit aussi SSH (plus de mot de passe ni de root, et seuls `ops`, `deploy` et `backup-sync` sont autorisés), puis active le pare-feu (22, 80 et 443).

### 6. Vérifier, puis fermer la session de secours

Une fois le workflow vert, depuis le terminal B :

```bash
ssh ops@ks true && ssh deploy@ks docker ps && echo ACCES_OK
```

Si tout répond, fermer le terminal A. Relancer ensuite le workflow à la main : le récapitulatif doit afficher `changed=0` (idempotence).

### 7. Garage (stockage S3 des sauvegardes)

Garage tourne en accessoire Kamal ([garage/config/deploy.yml](garage/config/deploy.yml)), dans le conteneur `garage-s3`. Son API S3 n'écoute que sur `127.0.0.1:3900`.

1. Créer les secrets `GARAGE_RPC_SECRET` et `GARAGE_ADMIN_TOKEN` dans l'environnement `production`.
2. Onglet Actions, workflow « Garage (Kamal) », Run workflow, action **`boot`**. Relancer ensuite avec **`details`** : le conteneur doit être `Up`.
3. Initialisation, **une seule fois**, depuis le poste :

   ```bash
   ssh deploy@ks
   alias garage='docker exec garage-s3 /garage'

   garage status                                   # noter l'ID du nœud (1re colonne)
   garage layout assign -z dc1 -c 200G <ID_DU_NOEUD>
   garage layout apply --version 1

   garage bucket create backups
   garage key create backup-writer                 # noter Key ID et Secret key
   garage key create home-sync                     # noter Key ID et Secret key
   garage bucket allow --read --write backups --key backup-writer
   garage bucket allow --read backups --key home-sync
   garage bucket info backups                      # vérifier les deux clés et leurs droits
   ```

   Ranger les deux paires de clés dans le gestionnaire de mots de passe. `backup-writer` ira dans les secrets `GARAGE_BACKUP_KEY_ID` et `GARAGE_BACKUP_KEY_SECRET` en phase 6, et `home-sync` servira à rclone sur la machine maison.

Les autres actions du workflow : `logs` (200 dernières lignes), `restart`, et `reboot`, qui recrée le conteneur après un changement de config ou de version. Les données sont dans les volumes Docker `garage_meta` et `garage_data`, qui survivent à un `reboot`.

### 8. mydoc

- L'image `ghcr.io/kolok/mydoc:<sha>` est construite par le workflow Release du dépôt mydoc, après une CI verte sur `main`.
- Elle est déployée par [deploy-app.yml](.github/workflows/deploy-app.yml), avec la config [mydoc/config/deploy.yml](mydoc/config/deploy.yml).
- Conteneurs :
  - `mydoc-web-<sha>` : Next.js, servi sur `https://mydoc.oudard.org` ;
  - `mydoc-collab-<sha>` : Hocuspocus, servi sur `wss://mydoc.oudard.org/collab` ;
  - `mydoc-db` : Postgres, sans port publié.
- Volumes : `mydoc_pg` (la base) et `mydoc_uploads` (les fichiers).

1. Le paquet GHCR `kolok/mydoc` doit être **public**, ou donner accès en lecture au dépôt `kimsufi-infra` (Package settings, Manage Actions access).
2. Premier déploiement : onglet Actions, « Déploiement mydoc (Kamal) », Run workflow, avec le **sha complet** du commit mydoc et la case **`setup`** cochée.
3. Déploiements suivants :
   - automatiques à chaque push sur `main` de mydoc, une fois `INFRA_DISPATCH_TOKEN` créé (voir [Token de déploiement automatique](#token-de-déploiement-automatique-infra_dispatch_token)) ;
   - ou à la main, avec le sha et sans `setup`.
4. Revenir à une version précédente : relancer le workflow à la main avec le sha d'avant.

Pour le dépannage, depuis le poste :

```bash
ssh deploy@ks docker ps --filter label=service=mydoc
ssh deploy@ks docker logs --tail 100 $(ssh deploy@ks docker ps -q --filter label=role=web)
ssh deploy@ks docker exec -it mydoc-db psql -U mydoc mydoc
```

### 8 bis. cosqua

- L'image `ghcr.io/kolok/cosqua:<sha>` est construite par le workflow Release du dépôt cosqua, après une CI verte sur `main`.
- Elle est déployée par [cosqua.yml](.github/workflows/cosqua.yml), avec la config [cosqua/config/deploy.yml](cosqua/config/deploy.yml).
- Au démarrage, le conteneur applique les migrations Prisma en attente (`prisma migrate deploy`), puis lance Next.js. Si les migrations échouent, le healthcheck ne passe pas et l'ancienne version reste en service. Le seed n'est jamais lancé.
- Conteneurs :
  - `cosqua-web-<sha>` : Next.js, servi sur `https://cosqua.oudard.org`, `https://cosqua.com` et `https://cosqua.fr` (un certificat par domaine) ;
  - `cosqua-db` : Postgres 17, sans port publié.
- Volume : `cosqua_pg`.
- Pas d'`AUTH_URL` : Auth.js prend l'hôte de la requête, ce qui permet la connexion sur chacun des trois domaines. La session reste propre à chaque domaine.

1. DNS : des enregistrements A vers `54.39.105.226` pour `cosqua.oudard.org`, `cosqua.com` et `cosqua.fr`, **avant** le premier déploiement. Sinon, Let's Encrypt échoue.
2. Le paquet GHCR `kolok/cosqua` doit être **public**, ou donner accès en lecture au dépôt `kimsufi-infra`.
3. Premier déploiement : onglet Actions, « Déploiement cosqua (Kamal) », Run workflow, avec le **sha complet** du commit cosqua et la case **`setup`** cochée.
4. Ensuite seulement, créer `INFRA_DISPATCH_TOKEN` dans kolok/cosqua ([Token de déploiement automatique](#token-de-déploiement-automatique-infra_dispatch_token)) : chaque release sera alors déployée automatiquement.
5. Super-admin, une seule fois : créer son compte sur `/signup`, puis le promouvoir :

   ```bash
   ssh deploy@ks docker exec cosqua-db psql -U cosqua cosqua -c "UPDATE \"User\" SET \"isSuperAdmin\" = true WHERE email = 'moi@example.org'"
   ```

   Attention : l'inscription est ouverte à tous.
6. SSO GitHub : une OAuth App n'accepte qu'une URL de callback. Sur un seul domaine, par exemple `https://cosqua.fr/api/auth/callback/github`, le bouton GitHub ne marche que sur ce domaine.

Dépannage :

```bash
ssh deploy@ks docker ps --filter label=service=cosqua
ssh deploy@ks docker logs --tail 100 $(ssh deploy@ks docker ps -q --filter label=service=cosqua --filter label=role=web)
ssh deploy@ks docker exec -it cosqua-db psql -U cosqua cosqua
```

### 8 ter. quizz

- L'image `ghcr.io/kolok/quizz:<sha>` est construite par le workflow Release du dépôt quizz, après une CI verte sur `main`.
- Elle est déployée par [quizz.yml](.github/workflows/quizz.yml), avec la config [quizz/config/deploy.yml](quizz/config/deploy.yml).
- Au démarrage, le conteneur applique les migrations Drizzle en attente (`scripts/migrate.ts`), puis lance le serveur Node (Next.js + Socket.IO). Si les migrations échouent, le healthcheck `/up` (qui interroge aussi la base) ne passe pas et l'ancienne version reste en service. Le seed n'est jamais lancé.
- Conteneurs :
  - `quizz-web-<sha>` : servi sur `https://quizz.oudard.org`, WebSockets compris (`/socket.io`) ;
  - `quizz-db` : Postgres 17, sans port publié.
- Volume : `quizz_pg`.
- Les parties en cours vivent en mémoire du conteneur : **un déploiement coupe les parties en cours**. Éviter de livrer pendant un quiz. Les quiz et les rapports des parties terminées sont en base.

1. DNS : un enregistrement A `quizz.oudard.org` vers `54.39.105.226`, **avant** le premier déploiement.
2. Le paquet GHCR `kolok/quizz` doit être **public**, ou donner accès en lecture au dépôt `kimsufi-infra`.
3. Premier déploiement : onglet Actions, « Déploiement quizz (Kamal) », Run workflow, avec le **sha complet** du commit quizz et la case **`setup`** cochée.
4. Ensuite seulement, créer `INFRA_DISPATCH_TOKEN` dans kolok/quizz ([Token de déploiement automatique](#token-de-déploiement-automatique-infra_dispatch_token)) : chaque release sera alors déployée automatiquement.
5. Comptes : chacun crée le sien sur `/register` (inscription ouverte à tous). Les joueurs n'ont pas besoin de compte.

Dépannage :

```bash
ssh deploy@ks docker ps --filter label=service=quizz
ssh deploy@ks docker logs --tail 100 $(ssh deploy@ks docker ps -q --filter label=service=quizz --filter label=role=web)
ssh deploy@ks docker exec -it quizz-db psql -U quizz quizz
```

### 9. techilearned (WordPress)

- Image construite par Kamal depuis [techilearned/Dockerfile](techilearned/Dockerfile) : WordPress 7.2, PHP 8.3, Apache, avec WP-CLI.
- Déployée par le workflow [techilearned.yml](.github/workflows/techilearned.yml), **uniquement à la main**.
- Conteneurs :
  - `techilearned-web-<sha>` : WordPress ;
  - `techilearned-db` : MariaDB 11.8, sans port publié.
- Volumes : `techilearned_db` (la base) et `techilearned_wp_content` (thèmes, plugins, médias).

1. Premier déploiement : onglet Actions, « techilearned (Kamal) », Run workflow, avec **`setup`** coché. Le site affiche l'écran d'installation de WordPress : **ne pas l'utiliser**, importer le site à la place.
2. Import, depuis le poste. Le script **écrase** la base et `wp-content`, et demande confirmation :

   ```bash
   # Répétition sur techi-test (remplace les URL)
   techilearned/scripts/import.sh dump.sql.gz wp-content.tar.gz https://techilearned.com https://techi-test.oudard.org
   # Jour J (même domaine)
   techilearned/scripts/import.sh dump.sql.gz wp-content.tar.gz
   ```

3. Mettre à jour WordPress : changer le tag dans le `Dockerfile`, pousser, puis lancer le workflow sans `setup`. Les plugins, eux, se mettent à jour depuis l'admin, car ils sont dans le volume.

WP-CLI sur le serveur :

```bash
ssh deploy@ks
docker exec -u www-data $(docker ps -q --filter label=service=techilearned --filter label=role=web) wp plugin list
```

### 10. Monitoring (Beszel et Dozzle)

Trois accessoires Kamal ([monitoring/config/deploy.yml](monitoring/config/deploy.yml)), pilotés par le workflow [monitoring.yml](.github/workflows/monitoring.yml) :

| Accessoire | Conteneur | Rôle | Accès |
| --- | --- | --- | --- |
| `hub` | `monitoring-hub` | Beszel : tableau de bord, historique, alertes | `https://monitor.oudard.org` |
| `agent` | `monitoring-agent` | Beszel : collecte CPU, RAM, disque, réseau, températures et conteneurs | aucun (réseau de l'hôte, 127.0.0.1 seulement) |
| `logs` | `monitoring-logs` | Dozzle : logs de tous les conteneurs, en lecture seule | `https://logs.oudard.org` |

- Les deux sites passent par kamal-proxy, qui doit déjà tourner : déployer mydoc d'abord.
- L'agent se connecte lui-même au hub par `127.0.0.1:8090`. Aucun port n'est ouvert vers l'extérieur.
- Dozzle a accès à `docker.sock`, ce qui équivaut à un accès root. Les actions (start, stop) et le shell sont désactivés par variables d'environnement, donc non modifiables depuis l'interface.
- Volumes :
  - `monitoring_beszel` : comptes, systèmes, alertes et historique, sauvegardé par restic ;
  - `monitoring_beszel_agent` : identité de l'agent ;
  - `monitoring_dozzle` : préférences.

Mise en service, **une seule fois**, sans aucune étape dans l'interface de Beszel :

1. DNS : enregistrements A `monitor.oudard.org` et `logs.oudard.org` vers `54.39.105.226`.
2. Secrets, dans l'environnement `production` :

   ```bash
   gh secret set BESZEL_USER_EMAIL --env production --repo kolok/kimsufi-infra
   gh secret set BESZEL_USER_PASSWORD --env production --repo kolok/kimsufi-infra
   openssl rand -hex 32 | gh secret set BESZEL_AGENT_TOKEN --env production --repo kolok/kimsufi-infra
   gh secret set DOZZLE_PASSWORD --env production --repo kolok/kimsufi-infra
   ```

   `BESZEL_USER_*` crée le compte admin de Beszel au premier démarrage du hub, ce qui évite que quelqu'un le prenne avant toi. Le workflow s'en sert aussi pour enregistrer l'agent. **Si tu changes ce mot de passe dans l'interface, mets aussi à jour le secret.** Ne pas activer la double authentification (`MFA_OTP`) : le workflow ne pourrait plus se connecter.
3. Workflow « Monitoring (Kamal) », accessoire **`all`**, action **`boot`**. Dans l'ordre :
   - le hub démarre ;
   - le workflow se connecte à son API, lit sa clé publique et active un token universel temporaire égal à `BESZEL_AGENT_TOKEN` ;
   - l'agent démarre et le hub crée le système `ks` à sa première connexion ;
   - le workflow attend que `ks` soit `up`, puis désactive le token universel. L'agent reste accepté, car le hub a retenu son token et son empreinte ;
   - Dozzle démarre.

   Il n'y a rien à copier depuis l'interface.
4. Vérifier sur `https://monitor.oudard.org` : le système `ks`, avec la liste des conteneurs dans l'onglet Docker.
5. Se connecter à `https://logs.oudard.org` avec l'utilisateur `admin` et `DOZZLE_PASSWORD`.
6. Mot de passe de Dozzle : la CI le hache (bcrypt) au démarrage, et seul le hash part sur le serveur, dans `users.yml`. Pour le changer, modifier le secret, puis lancer **`reboot`** sur `logs`.
7. Alertes, dans Beszel (Paramètres, Notifications, puis l'icône de cloche du système) : une URL de notification (e-mail SMTP, ntfy ou Telegram), puis des seuils, par exemple disque > 80 %, RAM > 90 % et système injoignable. Elles sont stockées dans le volume, pas dans le dépôt.
8. Disponibilité, **hors du serveur** : le monitoring tombe avec lui. Sur UptimeRobot (offre gratuite) ou équivalent, surveiller `https://mydoc.oudard.org/login`, `https://cosqua.fr/login`, `https://quizz.oudard.org/up`, `https://techi-test.oudard.org` (puis `https://techilearned.com`) et `https://monitor.oudard.org`. Ce dernier sert d'indicateur « serveur en vie ».

Ensuite :

- `details` et `logs` sont sans effet sur le serveur ;
- `reboot` recrée le conteneur, après un changement de config ou de version ;
- `restart` le redémarre simplement ;
- `all` traite `hub`, `agent` et `logs`, dans cet ordre.

Pour changer de version, modifier les tags dans `deploy.yml`, en gardant le hub et l'agent Beszel à la même version, pousser, puis lancer `reboot` sur `all`.

Ce que Beszel ne surveille pas : l'état du RAID (`cat /proc/mdstat`) et le SMART des NVMe, qui demanderait un agent privilégié.

---

## Réinstallation

Une réinstallation **efface tout le disque** : conteneurs, bases, Garage et sauvegardes locales. Avant de réinstaller un serveur en service, vérifier que la copie des sauvegardes sur la machine maison est à jour (voir PLAN.md, phase 6).

1. Réinstaller depuis le manager OVH avec les mêmes paramètres ([étape 1](#1-installer-le-système-manager-ovh)).
2. Oublier l'ancienne empreinte sur le poste, qui a changé avec la réinstallation :

   ```bash
   ssh-keygen -R 54.39.105.226
   ssh-keygen -R ks.oudard.org
   ```

3. Se connecter (`ssh ubuntu@ks`), en acceptant la nouvelle empreinte après l'avoir comparée à celle affichée sur le serveur.
4. Mettre à jour le secret `SSH_KNOWN_HOSTS` ([étape 3](#3-empreinte-du-serveur)). Sans cette mise à jour, la CI refuse de se connecter, et c'est voulu.
5. Rejouer le bootstrap ([étape 4](#4-bootstrap-seule-étape-jouée-depuis-le-poste)).
6. Lancer le workflow Serveur à la main ([étape 5](#5-configuration-complète-ci)), puis vérifier ([étape 6](#6-vérifier-puis-fermer-la-session-de-secours)).
7. Garage : workflow avec l'action `boot`, puis refaire l'initialisation ([étape 7](#7-garage-stockage-s3-des-sauvegardes)). Les clés S3 sont nouvelles, il faut donc mettre à jour `GARAGE_BACKUP_KEY_*` et la configuration rclone de la machine maison.
8. mydoc : workflow « Déploiement mydoc » avec `setup` coché, puis restauration de la base et du volume `mydoc_uploads` depuis la sauvegarde.

   Même chose pour cosqua : workflow « Déploiement cosqua » avec `setup` coché, puis restauration de la base `cosqua-db` depuis la sauvegarde (elle contient les comptes).

   Et pour quizz : workflow « Déploiement quizz » avec `setup` coché, puis restauration de la base `quizz-db`.

9. techilearned : workflow avec `setup` coché, puis `import.sh` avec le dump et le `wp-content` tirés de la sauvegarde.
10. Monitoring, après mydoc, qui démarre kamal-proxy. Deux cas :
    - **base neuve** : le hub recrée le compte admin depuis les secrets, le workflow réenregistre l'agent. Il ne reste qu'à recréer les alertes ;
    - **restauration** : restaurer le volume `monitoring_beszel` avant le boot.

    Dans les deux cas, lancer ensuite le workflow avec `all` et `boot` ([étape 10](#10-monitoring-beszel-et-dozzle)).
11. Briques suivantes, une fois écrites : les déploiements mydoc et techilearned avec `setup = true`, et restaurer les bases depuis la copie maison. Cette partie sera détaillée au fur et à mesure (voir PLAN.md).

Si la version d'Ubuntu change, adapter d'abord la vérification de [roles/preflight](ansible/roles/preflight/tasks/main.yml). Sinon, le playbook refuse de tourner.

## Dépannage

- **Banni par fail2ban** après des essais ratés : attendre 10 minutes, ou débannir depuis une autre IP avec `sudo fail2ban-client set sshd unbanip <IP>`.
- **Plus d'accès SSH du tout** : console KVM ou mode rescue dans le manager OVH. Tant que le serveur ne contient rien d'important, une réinstallation est plus rapide.
- **Le workflow attend sans démarrer** : tous les workflows du serveur partagent le verrou `concurrency: kimsufi`, et GitHub ne garde qu'un run en attente. Vérifier l'onglet Actions après plusieurs déclenchements rapprochés.
- **Avant une modification risquée**, simuler : workflow à la main avec la case « simulation », ou en local `ansible-playbook site.yml --check --diff`.
