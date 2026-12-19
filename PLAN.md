# Plan d'exécution — kimsufi-infra

## Objectif

Héberger sur le Kimsufi deux applications et leurs bases :

- **mydoc** : Next.js et PostgreSQL, sur `mydoc.oudard.org`.
- **techilearned.com** : WordPress et MariaDB, migré depuis son hébergement actuel.

Tout est décrit dans le dépôt `kimsufi-infra` et déployé par GitHub Actions, avec une brique par workflow :

| Brique | Rôle | Outil | Workflow |
|---|---|---|---|
| 1. Serveur | système, Docker, utilisateurs, SSH, pare-feu, swap | Ansible | `server.yml` |
| 2. Garage | stockage S3 local pour les sauvegardes | Kamal (service annexe) | `garage.yml` |
| 3. Sauvegardes | dumps et fichiers, chiffrés par restic vers Garage | Ansible et cron | `backup.yml` |
| 4. mydoc | appli, serveur collab, Postgres | Kamal | `deploy-app.yml` |
| 5. techilearned | WordPress, MariaDB | Kamal | `techilearned.yml` |
| 6. Monitoring | Beszel (matériel et conteneurs), Dozzle (logs) | Kamal (services annexes) | `monitoring.yml` |

Les sauvegardes passent après la création des deux bases, et la bascule DNS de techilearned.com vient en dernier, une fois les sauvegardes testées.

## Fiche du serveur

| Élément | Valeur |
| --- | --- |
| IP | `54.39.105.226` |
| Nom d'hôte | `ks.oudard.org` |
| Système | Ubuntu 26.04 LTS (`resolute`), amd64, RAID 1 logiciel, 8 cœurs, 31 Gio de RAM |
| Clé SSH perso | `~/.ssh/id_ed25519_kimsufi` (avec phrase de passe) : OVH, `ops`, `deploy`, `backup-sync` |
| Clé SSH CI | `~/.ssh/id_ed25519_kimsufi_ci` (sans phrase de passe) : secret `DEPLOY_SSH_KEY`, `deploy` et `ops` |

## Instruction d'exécution du plan

A chaque étape, tu mets à jour le README.md avec les explications

---

## Phase 0 : préparation (≈ 1 h)

1. **Installer Ansible sur ton poste** avec `brew install ansible` ou `pipx install --include-deps ansible`. Un simple `pip install` est refusé par le Python de macOS (erreur « externally-managed-environment »).
2. **Paires de clés SSH**, toutes en **ed25519** (fait) :
   - **perso** : `~/.ssh/id_ed25519_kimsufi`, **avec** phrase de passe. C'est la seule qu'on donne à OVH à l'installation, et celle avec laquelle tu te connectes en `ubuntu`, puis en `ops` et `deploy`. Sur macOS, `ssh-add --apple-use-keychain ~/.ssh/id_ed25519_kimsufi` évite de retaper la phrase de passe ;
   - **ci** : `~/.ssh/id_ed25519_kimsufi_ci`, **sans** phrase de passe, pour GitHub Actions. Le contenu de la clé privée va dans le secret `DEPLOY_SSH_KEY` ;
   - **sync** : pas de clé dédiée, la synchronisation des sauvegardes utilise la clé perso. Sur le serveur, l'utilisateur `backup-sync` l'accepte avec des options restrictives (tunnel vers Garage uniquement), indépendamment des droits qu'elle a sur `ops`. Conséquence : la tâche planifiée tourne sur ton Mac, dans ta session, avec la clé chargée dans le trousseau. Si un jour la synchro part sur une autre machine (NAS, Raspberry Pi), lui créer une clé à elle plutôt que d'y copier la clé perso.

   Seules les clés **publiques** (`.pub`) vont dans OVH et dans `group_vars/all.yml`. La clé `ci` n'est pas donnée à OVH : c'est Ansible qui l'installe.
3. **Créer l'environnement GitHub `production`** dans `kimsufi-infra`. Pour l'instant, n'y mettre que ce qui sert aux phases 1 et 2 : la variable `SERVER_IP` (`54.39.105.226`) et le secret `DEPLOY_SSH_KEY` (contenu de `~/.ssh/id_ed25519_kimsufi_ci`). Les autres secrets seront ajoutés au moment où chaque brique en a besoin, pour qu'aucun rôle ne s'active trop tôt avec des valeurs incomplètes.
4. **Générer les mots de passe des bases en hexadécimal** (`openssl rand -hex 32`). Ils vont dans des URL de connexion, où les caractères `/`, `+`, `@` ou `=` posent problème.
5. **Garder une copie du futur `RESTIC_PASSWORD` hors de GitHub**, par exemple dans un gestionnaire de mots de passe.

## Phase 1 : installation du système (≈ 30 min, dans le manager OVH)

1. Installer Ubuntu 26.04 LTS (c'est la version installée ; le plan visait 24.04 au départ, le code a été adapté), en RAID 1 logiciel s'il y a deux disques. Les champs du formulaire :

   | Champ | Valeur | Pourquoi |
   | --- | --- | --- |
   | **Nom d'hôte** | `ks.oudard.org` (ou `srv1.oudard.org`) | Un FQDN sur un domaine que tu contrôles, qui nomme la machine et pas une appli : mydoc et techilearned ne sont que des sites hébergés dessus, et changeront peut-être de serveur un jour. |
   | **Clé SSH** | le contenu de `~/.ssh/id_ed25519_kimsufi.pub` (une ligne `ssh-ed25519 AAAA… commentaire`) | Elle est posée pour l'utilisateur `ubuntu`. C'est elle que `bootstrap.yml` utilise. |
   | **Cloud-init Config Drive Metadata** | **vide** | Tout ce que cloud-init pourrait faire (utilisateurs, paquets, clés) est déjà décrit dans Ansible. Le mettre aussi ici créerait une deuxième source de vérité, non versionnée et rejouée à chaque réinstallation. |
   | **Script de post-installation** | **vide** | Même raison : il s'exécute une seule fois, hors du dépôt, et ses erreurs ne sont visibles nulle part. Le moindre réglage (swap, fuseau, paquets) appartient au rôle `base`. |

   Le serveur doit sortir de l'installation dans l'état le plus nu possible : c'est ce qui permet de rejouer `bootstrap.yml` puis `site.yml` après n'importe quelle réinstallation et d'obtenir le même résultat.
2. **Partitionnement : une seule partition utile, `/`, sur tout l'espace.** C'est le choix le plus simple pour un serveur mono-usage : Docker stocke tout (images, volumes des bases, Garage) sous `/var/lib/docker`, et un disque découpé finit toujours par avoir une partition pleine à côté d'une partition vide.
   - Dans le partitionnement personnalisé du formulaire OVH, supprimer `/home`, `/var` ou toute autre grosse partition proposée par défaut, et étendre `/` à « tout l'espace restant ».
   - Garder ce qu'OVH impose : la partition EFI (`/boot/efi`, créée d'office en UEFI) et `/boot` s'il refuse de l'enlever. Elles ne font que quelques centaines de Mo.
   - **Pas de partition de swap** : le swap est un fichier `/swapfile` créé par le rôle `base`. Sa taille est dans le code et peut changer sans repartitionner.
   - Avec deux disques, choisir RAID 1 pour `/` : le résultat reste une seule partition, en miroir sur les deux disques.
   - Disposition réelle sur ce serveur (2 × ~420 Gio) : `/boot` 1 Gio en RAID 1, `/` (410 Gio, `/dev/md3`) en RAID 1, et la partition swap d'OVH (2 × 512 Mio, hors RAID) **conservée**. Le fichier `/swapfile` du rôle `base` s'y ajoute.
3. Vérifier l'utilisateur par défaut avec `ssh -i ~/.ssh/id_ed25519_kimsufi ubuntu@54.39.105.226`. Sur les modèles OVH, c'est en général `ubuntu`, et root est désactivé.
4. Récupérer l'empreinte du serveur avec `ssh-keyscan 54.39.105.226` (et `ssh-keyscan ks.oudard.org` une fois le DNS propagé, pour que les deux noms soient reconnus). La comparer à ce qu'affiche `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` dans ta session, puis la mettre dans le secret `SSH_KNOWN_HOSTS`. Chaque réinstallation change cette empreinte.
5. DNS : créer des enregistrements A vers `54.39.105.226` pour `ks.oudard.org` (le nom d'hôte), `mydoc.oudard.org`, `techi-test.oudard.org`, `monitor.oudard.org` et `logs.oudard.org` dès maintenant, pour laisser le temps à la propagation. Optionnel : régler le reverse DNS de l'IP sur `ks.oudard.org` dans le manager OVH (rubrique IP).
6. Sur ton poste, ajouter dans `~/.ssh/config` :

   ```ssh-config
   Host ks
     HostName 54.39.105.226
     IdentityFile ~/.ssh/id_ed25519_kimsufi
     IdentitiesOnly yes
     AddKeysToAgent yes
     UseKeychain yes
   ```

   Puis `ssh ubuntu@ks`, `ssh ops@ks`, etc. `IdentitiesOnly` évite que l'agent propose d'abord d'autres clés : au-delà de quelques refus, sshd coupe la connexion et fail2ban peut te bannir.

Tant que le serveur est vide, un échec ne coûte qu'une réinstallation : on peut tester sur la vraie machine sans crainte.

---

## Phase 2 : coder la brique 1 (Ansible)

### 2.1 Structure du dossier

```
ansible/
  ansible.cfg
  requirements.yml        # collections community.general et ansible.posix
  inventory.yml
  group_vars/all.yml      # clés publiques, fuseau, taille du swap…
  bootstrap.yml           # premier passage uniquement, en tant qu'ubuntu
  site.yml                # tous les passages suivants, en tant qu'ops
  roles/
    preflight/            # vérifications avant toute modification
    base/
    docker/
    users/                # utilisateurs, puis durcissement SSH
    firewall/
    backup/               # écrit maintenant, activé en phase 6
```

### 2.2 Séparer le premier passage des suivants

Le premier passage est le seul à se connecter en `ubuntu`, et c'est lui qui retire cet accès. Le mélanger avec les passages normaux est la principale source de blocage, d'où deux playbooks :

- **`bootstrap.yml`**, joué une seule fois depuis ton poste :

  ```bash
  ansible-playbook bootstrap.yml -e ansible_user=ubuntu
  ```

  Il crée `ops` (groupe sudo, sudo sans mot de passe dans `/etc/sudoers.d/ops`, avec `validate: visudo -cf %s`) et installe ses clés autorisées. Rien d'autre : il ne touche pas encore à SSH.

- **`site.yml`**, joué ensuite toujours en tant qu'`ops`, depuis ton poste ou depuis la CI. C'est lui qui durcit SSH et retire l'accès à `ubuntu`.

Dans l'inventaire, mettre `ansible_user: ops`. Une valeur définie dans l'inventaire passe avant l'option `-u` de la ligne de commande : pour forcer un autre utilisateur, il faut `-e ansible_user=...`.

Avant de lancer `site.yml`, vérifier `ssh ops@IP` puis `sudo -v`. Si ça ne marche pas, l'accès `ubuntu` est encore là pour corriger.

### 2.3 Rôle `preflight` : refuser de tourner si la config est incomplète

Joué en premier dans les deux playbooks. Il contient des `ansible.builtin.assert` qui vérifient :

- qu'aucune clé de `group_vars` n'est restée en exemple (aucune ne contient `AAAA...`) et que la liste des clés admin n'est pas vide ;
- que le système est bien Ubuntu 26.04 en amd64 (`ansible_distribution_version`, `ansible_architecture`).

```yaml
- ansible.builtin.assert:
    that:
      - admin_ssh_keys | length > 0
      - (admin_ssh_keys + [ci_ssh_key]) | select('search', 'AAAA\\.\\.\\.') | list | length == 0
    fail_msg: "Clés SSH manquantes ou restées en exemple dans group_vars/all.yml"
```

Ces quelques lignes évitent de remplacer les clés d'`ops` par des valeurs invalides, ce qui bloquerait tout accès au serveur.

### 2.4 Rôle `base`

- **Paquets** : `ca-certificates`, `curl`, `ufw`, `fail2ban`, `unattended-upgrades`, `rsync`, `htop`.
- **Mise à niveau complète** (`apt upgrade: dist`) : derrière un tag (`tags: [upgrade, never]`), pour qu'elle ne tourne qu'à la demande. Sinon, chaque push sur `ansible/**` met la prod à niveau : une mise à jour de `containerd` redémarre tous les conteneurs, et une mise à jour du noyau reste en attente de redémarrage.
- **Mises à jour de sécurité automatiques** : configurer `/etc/apt/apt.conf.d/20auto-upgrades`. C'est ce mécanisme qui gère les correctifs au quotidien, pas Ansible.
- **Fuseau horaire** avec `community.general.timezone`.
- **Swap** : `fallocate` avec `creates: /swapfile`, puis `mkswap` et `swapon` seulement si le fichier vient d'être créé (`when: <résultat>.changed`), et enfin `ansible.posix.mount` pour le rendre permanent. Vérifier d'abord si le modèle OVH a déjà créé une partition de swap.
- **fail2ban** : démarré et activé. La configuration par défaut protège SSH. Des essais ratés depuis ton IP pendant la mise au point peuvent te faire bannir quelques minutes.

### 2.5 Rôle `docker`

- Dépôt officiel Docker : clé dans `/etc/apt/keyrings/docker.asc`, puis le dépôt avec `signed-by`, sans l'ancien `apt-key`.
- Paquets `docker-ce`, `docker-ce-cli`, `containerd.io` et `docker-buildx-plugin`.
- `/etc/docker/daemon.json` avec la rotation des logs (`max-size`, `max-file`), et un handler `Restart docker`. Après la mise en service, toute modification de ce fichier redémarre tous les conteneurs.
- Ce rôle passe **avant** `users` : le groupe `docker` doit exister au moment de créer `deploy`.

### 2.6 Rôle `users`

- **`ops`** : déjà créé par le bootstrap. Ce rôle le maintient, pour que la configuration reste décrite dans le code.
- **`deploy`** : groupe `docker`, sans sudo. Clés autorisées : la tienne et celle de la CI. C'est l'utilisateur de Kamal.
- **`backup-sync`** : shell `/usr/sbin/nologin`. Sa clé autorisée est ta clé perso (pas de clé de synchro dédiée), et elle porte les options `restrict,port-forwarding,permitopen="127.0.0.1:3900"` : elle ne permet qu'un tunnel vers Garage.
- **`authorized_key` avec `exclusive: true`** : le fichier ne contient que ce qui est dans le code. C'est voulu, et c'est pour ça que les vérifications de `preflight` sont indispensables.
- **Durcissement SSH**, dans `/etc/ssh/sshd_config.d/10-hardening.conf` :

  ```
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  PermitRootLogin no
  AllowUsers ops deploy backup-sync
  ```

  Le préfixe `10-` compte : sshd garde la première valeur rencontrée, et `50-cloud-init.conf` peut réactiver l'authentification par mot de passe.

- **Valider avant de recharger** : une tâche `command: sshd -t` (avec `changed_when: false`) juste après la copie du fichier, puis seulement le handler `reload ssh`. Une config invalide fait échouer le playbook au lieu de casser sshd.
- **Ubuntu (depuis 24.04)** active SSH par socket (`ssh.socket`). Vérifier que le handler recharge bien le service actif, sans échouer sur un service considéré comme inactif.

### 2.7 Rôle `firewall`

- ufw : SSH, 80 et 443 autorisés en entrée, tout le reste refusé, puis activation. L'autorisation de SSH doit être posée **avant** l'activation.
- **Docker contourne ufw pour les ports publiés.** Règle à tenir dans tout le dépôt : seul le proxy de Kamal publie des ports (80 et 443). Les bases et Garage ne publient rien, ou seulement sur `127.0.0.1`. Le noter en commentaire dans le rôle.

### 2.8 Rôle `backup` (écrit maintenant, activé en phase 6)

- **Condition d'activation** : il ne s'installe que si **tous** ses secrets sont fournis (`RESTIC_PASSWORD` et les deux clés Garage), pas seulement le mot de passe restic. Sinon, il affiche un message et ne fait rien.
- **Contenu** : le script de sauvegarde dans le dossier de `deploy`, un fichier d'environnement en `0600` installé avec `no_log: true`, le cron de 3 h 30 au nom de `deploy`, et un logrotate pour le journal.
- **Le script** :
  - ne fait un dump que pour les bases dont le conteneur existe, pour pouvoir tourner avant que les deux applis soient déployées ;
  - initialise le dépôt restic s'il n'existe pas ;
  - enchaîne `backup`, `forget --prune` et `check` ;
  - pingue healthchecks.io seulement si tout a réussi.
- **Les secrets** sont lus avec `lookup('env', ...)` : la CI les fournit comme variables d'environnement, rien n'est commité.

### 2.9 Tester avant le serveur

1. `ansible-lint` et `ansible-playbook --syntax-check`, en local et dans la CI, à chaque push.
2. Premier vrai test sur le serveur vide. Seul le bootstrap passe par le poste, tout le reste passe par la CI :
   1. **Terminal A**, session de secours, à garder ouverte jusqu'à la fin : `ssh ubuntu@ks`.
   2. **Terminal B**, bootstrap : `cd ansible && ansible-playbook bootstrap.yml -e ansible_user=ubuntu --diff`.
   3. **Terminal B**, vérification : `ssh ops@ks 'sudo -n true && echo SUDO_OK'`.
   4. Vérifier les secrets de l'environnement `production` : `DEPLOY_SSH_KEY` et `SSH_KNOWN_HOSTS`.
   5. Pousser sur `main` : le workflow `server.yml` lance le lint, puis `site.yml --diff` en tant qu'`ops`.
   6. **Terminal B**, une fois le workflow vert : `ssh ops@ks true && ssh deploy@ks docker ps && echo ACCES_OK`. Seulement après, fermer le terminal A.
3. **Vérifier que le playbook est idempotent** : relancer le workflow à la main (onglet Actions, « Run workflow »). Le récapitulatif doit afficher `changed=0`. Toute tâche encore en « changed » est à corriger (souvent une tâche `command` ou `shell` sans `creates` ni `changed_when`).
4. Une fois en service, `--check --diff` sert de simulation avant chaque modification. Sur un serveur vide, il échoue sur Docker (le dépôt n'est pas encore ajouté), c'est normal.

### 2.10 Workflow `server.yml`

- Déclenchement sur les push vers `ansible/**`, et à la main (`workflow_dispatch`) avec deux entrées : les tags à jouer et une case pour le mode simulation.
- Étapes :
  1. checkout ;
  2. installation d'Ansible ;
  3. `ansible-galaxy collection install -r requirements.yml` ;
  4. agent SSH chargé avec `DEPLOY_SSH_KEY` ;
  5. écriture de `SSH_KNOWN_HOSTS` dans `~/.ssh/known_hosts` ;
  6. `ansible-playbook site.yml --diff`.

  Garder `host_key_checking` actif.
- Il ne joue que `site.yml`, jamais le bootstrap.
- **Verrou commun** `concurrency: kimsufi` sur tous les workflows. Limite de GitHub : un seul run peut attendre dans le groupe. Si un troisième arrive, celui qui attendait est annulé sans bruit. Après plusieurs déclenchements rapprochés, vérifier l'onglet Actions.

Quand tout est validé, poser un tag git (`brique-1-ok`) et ne plus passer par le poste pour cette brique, sauf dépannage.

---

## Phase 3 : brique 2, Garage

Code : [garage/config/deploy.yml](garage/config/deploy.yml), [garage/config/garage.toml](garage/config/garage.toml) et [.github/workflows/garage.yml](.github/workflows/garage.yml). Version retenue : Garage **v2.6.0** et Kamal **2.12.0**, vérifiées le 16/12/2026.

- Accessoire Kamal `s3`, qui donne le conteneur `garage-s3`. Les données sont dans les volumes Docker nommés `garage_meta` et `garage_data`. L'API S3 n'est publiée que sur `127.0.0.1:3900`.
- Aucun secret dans `garage.toml` : Garage lit `GARAGE_RPC_SECRET` et `GARAGE_ADMIN_TOKEN` dans son environnement.
- **Pas de `GHCR_READ_TOKEN` pour Garage** : l'image est publique, et le registre déclaré est un `localhost` fictif, pour que Kamal ne tente aucun `docker login`. Le token GHCR ne servira qu'en phase 4, pour mydoc.
- Le workflow vérifie la config (`kamal config`) à chaque push. Il n'agit sur le serveur qu'à la main, avec les actions `details`, `logs`, `boot`, `reboot` et `restart`.

Étapes :

1. Ajouter les secrets `GARAGE_RPC_SECRET` et `GARAGE_ADMIN_TOKEN`, tous deux générés avec `openssl rand -hex 32`.
2. Lancer le workflow Garage avec l'action `boot`, puis `details` pour vérifier que le conteneur tourne.
3. Initialiser Garage une fois, depuis une session `ssh deploy@ks` : layout, bucket `backups`, clé `backup-writer` en lecture et écriture, clé `home-sync` en lecture seule (commandes dans le README). Les clés s'affichent dans ton terminal, pas dans les logs de la CI. Les ranger tout de suite dans le gestionnaire de mots de passe. `backup-writer` n'ira dans les secrets GitHub qu'en phase 6.
4. Pour changer de version : lire les notes de version de Garage, modifier le tag dans `deploy.yml`, pousser, puis lancer l'action `reboot`.

## Phase 4 : brique 4, mydoc

Architecture retenue (testée en local : build de l'image, migrations, `/login` en 200, collab qui répond) :

- **Dépôt mydoc** : `Dockerfile` (une image pour les deux processus), `.dockerignore`, et `.github/workflows/release.yml`.
  - Ce workflow se déclenche **quand la CI a réussi sur `main`** (`workflow_run`). Il n'y a donc pas besoin de toucher à `ci.yml`, et les tests ne tournent qu'une fois.
  - Il publie `ghcr.io/kolok/mydoc:<sha>` (et `latest`) avec le label `service=mydoc` exigé par Kamal.
  - `NEXT_PUBLIC_COLLAB_URL=wss://mydoc.oudard.org/collab` est figé au build.
- **kimsufi-infra** : [mydoc/config/deploy.yml](mydoc/config/deploy.yml) et [.github/workflows/deploy-app.yml](.github/workflows/deploy-app.yml).
  - Rôle `web` : à son démarrage, l'image lance les migrations drizzle, puis `next start` sur le port 3100. Le domaine `mydoc.oudard.org` est en HTTPS, avec un healthcheck sur `/login`.
  - Rôle `collab` : `tsx collab/server.ts` sur le port 3101, routé sous `/collab` (préfixe retiré). Il hérite du HTTPS de `web` : kamal-proxy règle le TLS sur le service racine, et Kamal refuse deux rôles `ssl: true` sur le même domaine.
  - Accessoire `db` (`mydoc-db`) en `postgres:16-alpine`, sans port publié. Ses données sont dans le volume `mydoc_pg`.
  - Les uploads sont dans le volume `mydoc_uploads`, sauvegardé par restic (rôle `backup`).
  - **Pas de `GHCR_READ_TOKEN`** : Kamal lit l'image avec le `GITHUB_TOKEN` du workflow (`packages: read`). Il faut seulement que le paquet GHCR soit public, ou qu'il donne accès au dépôt `kimsufi-infra`.
- ProConnect : secrets laissés vides, ce qui masque le bouton. La connexion par mot de passe reste active (`ENABLE_PASSWORD_AUTH=true`). **Attention : n'importe qui peut alors créer un compte.** Désactiver l'inscription dès que ProConnect est en place.

Étapes :

1. Dans le dépôt mydoc, commiter `Dockerfile`, `.dockerignore` et `.github/workflows/release.yml`, puis pousser sur `main`. La CI passe, puis Release publie l'image. **`INFRA_DISPATCH_TOKEN` n'existe pas encore**, donc aucun déploiement ne part.
2. Paquet `ghcr.io/kolok/mydoc` (GitHub, Packages, Package settings) : le passer en **public**, puisque le dépôt l'est déjà. À défaut, dans « Manage Actions access », ajouter `kimsufi-infra` en lecture.
3. Ajouter les secrets `MYDOC_DB_PASSWORD` (`openssl rand -hex 32`) et `MYDOC_BETTER_AUTH_SECRET` (`openssl rand -base64 32`) dans l'environnement `production` de `kimsufi-infra`. `MYDOC_PROCONNECT_CLIENT_ID` et `MYDOC_PROCONNECT_CLIENT_SECRET` sont facultatifs.
4. Premier déploiement à la main : workflow « Déploiement mydoc », avec le sha complet du commit et `setup` coché. Kamal démarre son proxy, Postgres et l'appli.
5. **Ensuite seulement**, créer `INFRA_DISPATCH_TOKEN` dans le dépôt mydoc. C'est un token fine-grained limité à `kolok/kimsufi-infra`, avec la permission *Contents: Read and write*, et un rappel pour son expiration. À partir de là, chaque push sur `main` qui passe la CI est déployé.
6. Tester le site, puis l'édition à deux navigateurs pour la collaboration en temps réel (`wss://mydoc.oudard.org/collab`).

## Phase 5 : brique 5, techilearned (jusqu'à la répétition)

Architecture retenue, testée en local : build de l'image, installation de WordPress, et import d'un faux dump MySQL 8 avec remplacement d'URL.

- [techilearned/Dockerfile](techilearned/Dockerfile) part de `wordpress:7.2-php8.3-apache` et ajoute WP-CLI 3.0.1, copié depuis `wordpress:cli`. On peut ainsi lancer `docker exec -u www-data <conteneur> wp …`, sans les problèmes d'uid et de configuration d'un conteneur `wordpress:cli` séparé. Le fichier [php.ini](techilearned/php.ini) monte la limite d'upload à 64 Mo.
- [techilearned/config/deploy.yml](techilearned/config/deploy.yml) :
  - **Kamal construit l'image** et la pousse sur `ghcr.io/kolok/techilearned` avec le `GITHUB_TOKEN`. Il n'y a donc pas de workflow de build séparé, et le label `service` est ajouté automatiquement.
  - Domaine `techi-test.oudard.org` en HTTPS. Le healthcheck vise un fichier statique (`/wp-includes/images/blank.gif`) et passe donc même avant l'import.
  - Accessoire `db` (`techilearned-db`) en `mariadb:11.8` (LTS), sans port publié. Ses données sont dans le volume `techilearned_db`.
  - `wp-content` est dans le volume `techilearned_wp_content`, sauvegardé par restic.
  - `wp-config.php` est généré par l'image à partir des variables `WORDPRESS_*`. Les mises à jour automatiques du cœur sont désactivées, puisque le cœur vient de l'image, et l'éditeur de fichiers de l'admin aussi.
  - **Les 8 clés et salts sont dérivés d'un seul secret**, `TECHI_WP_SALT_SEED`, par un sha256 calculé dans `.kamal/secrets`. Conséquence : l'import déconnecte les utilisateurs une fois.
- [.github/workflows/techilearned.yml](.github/workflows/techilearned.yml) vérifie la config et lance shellcheck à chaque push. Le build et le déploiement ne partent qu'à la main, avec une option `setup`.
- [techilearned/scripts/import.sh](techilearned/scripts/import.sh) se lance depuis le poste. Il envoie le dump et `wp-content` directement par SSH. Il recrée la base, corrige la collation MySQL 8 et ignore les `CREATE DATABASE` et `USE`. Il extrait `wp-content` avec le propriétaire uid 33. En option, il remplace les URL (http et https, avec et sans www, en gérant les données sérialisées). Il finit par `update-db`, puis vide le cache et régénère les permaliens.
- Le rôle `docker` purge chaque semaine les volumes anonymes : l'image WordPress en crée un par déploiement.

Étapes :

1. **Exporter le site d'origine** :
   - le dump de la base (`.sql` ou `.sql.gz`), avec `mysqldump`, phpMyAdmin ou l'outil de l'hébergeur ;
   - `wp-content` en `.tar.gz`. Retirer au besoin les caches et les anciennes sauvegardes (`cache/`, `updraft/`, `ai1wm-backups/`…) ;
   - le **préfixe des tables**, à lire dans `$table_prefix` de l'ancien `wp-config.php`. C'est la seule information à reprendre de ce fichier.
2. Ajouter les secrets `TECHI_DB_PASSWORD` et `TECHI_DB_ROOT_PASSWORD` (`openssl rand -hex 32` chacun), `TECHI_WP_SALT_SEED` (`openssl rand -hex 32`) et `TECHI_TABLE_PREFIX` (par exemple `wp_`).
3. Lancer le workflow techilearned avec `setup` coché. Kamal construit l'image, démarre MariaDB et WordPress. Le site affiche l'installation de WordPress : **ne pas la faire**.
4. Importer en répétition, depuis le poste :

   ```bash
   techilearned/scripts/import.sh dump.sql.gz wp-content.tar.gz https://techilearned.com https://techi-test.oudard.org
   ```

5. Vérifier sur `https://techi-test.oudard.org` : pages, images, connexion à l'admin, formulaires. Vérifier aussi que les plugins fonctionnent sous PHP 8.3 (Outils, Santé du site, et le journal du conteneur).

## Phase 6 : brique 3, sauvegardes

1. Ajouter les secrets `RESTIC_PASSWORD`, `GARAGE_BACKUP_KEY_ID`, `GARAGE_BACKUP_KEY_SECRET` et `BACKUP_HEALTHCHECK_URL`.
2. Lancer le workflow Sauvegardes avec `install`, puis `run-now`, puis `snapshots`.
3. Chez toi :
   - configurer rclone avec la clé Garage `home-sync`, à travers le tunnel SSH ouvert par `backup-sync@54.39.105.226` avec `~/.ssh/id_ed25519_kimsufi` (`ssh -N -L 3900:127.0.0.1:3900 backup-sync@54.39.105.226`) ;
   - planifier la synchronisation une fois par jour, loin de la fenêtre 3 h 30 à 4 h 30 ;
   - ajouter un deuxième ping healthchecks.io à la fin.
4. **Tester une restauration des deux bases** depuis la copie locale, dans des bases de test.

## Phase 6 bis : brique 6, monitoring

Code : [monitoring/config/deploy.yml](monitoring/config/deploy.yml) et [.github/workflows/monitoring.yml](.github/workflows/monitoring.yml). Versions retenues : Beszel **0.21.2** et Dozzle **v11.6.3**, vérifiées le 18/12/2026. Le modèle est celui de Garage : uniquement des accessoires, une validation à chaque push, et des actions sur le serveur seulement à la main.

- **Beszel** (`hub`, `agent`) sur `monitor.oudard.org` : CPU, RAM, disque, réseau, températures, et chaque conteneur, avec des alertes.
  - Le hub est exposé par kamal-proxy (accessoire avec `proxy:`) et publié sur `127.0.0.1:8090` pour l'agent.
  - L'agent est sur le réseau de l'hôte et se connecte lui-même au hub, en WebSocket (`HUB_URL`, `KEY`, `TOKEN`). Il écoute sur `127.0.0.1:45876` seulement.
  - **Enregistrement de l'agent entièrement en CI.** Le workflow se connecte à l'API du hub avec le compte admin, y lit la clé publique (`/api/beszel/info`) et active un token universel temporaire égal au secret `BESZEL_AGENT_TOKEN`. Il démarre ensuite l'agent, attend que le système `ks` soit `up`, puis désactive le token universel. Le hub garde le token dans l'empreinte de l'agent, qui reste accepté après les redémarrages. Testé en local avec Beszel 0.21.2 : démarrage, redémarrage du hub et de l'agent, `reboot` sans doublon, mauvais mot de passe.
  - Le compte admin est créé au premier démarrage depuis `BESZEL_USER_EMAIL` et `BESZEL_USER_PASSWORD` : personne ne peut le prendre avant toi.
- **Dozzle** (`logs`) sur `logs.oudard.org` : les logs de tous les conteneurs.
  - Authentification `simple`, avec un `users.yml` rendu par Kamal (ERB) : le secret `DOZZLE_PASSWORD` y est haché en bcrypt dans la CI, et seul le hash part sur le serveur.
  - Actions, shell et assistant d'installation désactivés par l'environnement.
- **Pas de tampon dans kamal-proxy** pour les deux : leurs interfaces sont en flux continu (SSE).
- **Aucun changement à Ansible ni à ufw** : rien n'est publié en dehors de kamal-proxy. Le volume `monitoring_beszel` est ajouté aux sauvegardes.
- **Disponibilité** : des checks externes (UptimeRobot ou équivalent) sur les sites et sur `monitor.oudard.org`, parce que le monitoring tombe avec le serveur.

Étapes : voir le README, section « 10. Monitoring ». Une fois validé, poser le tag `brique-6-ok`.

Vérifications :

- `nmap -p 8090,8080,45876 54.39.105.226` depuis l'extérieur : tous les ports sont fermés ;
- Dozzle refuse l'accès sans identifiants ;
- le disque affiché par Beszel correspond à `df -h /`. Sinon, monter `/:/extra-filesystems/root:ro` dans l'agent ;
- une alerte de test arrive bien ;
- `volume-monitoring_beszel.tar` est présent dans le snapshot restic suivant.

## Phase 7 : bascule de techilearned.com

1. Vérifier où sont gérés la zone DNS et les e-mails du domaine. S'ils sont chez l'hébergeur actuel, ne pas résilier à l'aveugle.
2. Regarder le TTL actuel avec `dig`. Le baisser à 300 s au moins une durée de TTL avant la bascule.
3. Le jour J :
   - geler l'ancien site ;
   - refaire un export frais et le réimporter, sans remplacement de domaine ;
   - faire pointer `techilearned.com` et `www` vers le Kimsufi.
4. Vérifier que les certificats HTTPS sont bien émis (à la première requête).
5. Ensuite :
   - retirer `techi-test` de la config et redéployer ;
   - installer un plugin SMTP pour les e-mails ;
   - garder l'ancien hébergement une semaine.

---

## Points d'attention

- **La vraie sauvegarde est la copie locale.** Garage est sur le même disque que la prod. Les deux alertes healthchecks.io, côté serveur et côté maison, sont indispensables, et un Mac en veille ne lance pas ses tâches.
- **Au premier passage Ansible, garder la session ouverte** jusqu'à avoir vérifié l'accès `ops` depuis un autre terminal.
- **Poser un tag git chaque fois qu'une brique est validée**, pour pouvoir revenir à une version qui marchait.
- **Le RAID n'est pas surveillé** : Beszel ne lit pas `/proc/mdstat`. Piste : un cron qui pingue healthchecks.io tant que le RAID est sain.
- **Penser à l'expiration des tokens GitHub.** Le jour où l'un expire, les déploiements échouent sans prévenir.
