# FrankenPHP buildpack pour Scalingo

Ce dépôt fournit un buildpack Scalingo qui installe une version précompilée de FrankenPHP dans l’application.
Le code de l’application reste dans le répertoire de build Scalingo : il n’est pas intégré au binaire FrankenPHP.

## Contenu du buildpack

- `bin/detect` : active le buildpack lorsqu’un `composer.json` est présent.
- `bin/compile` : télécharge le binaire FrankenPHP, vérifie éventuellement son SHA-256 et installe les dépendances Composer de production.
- `bin/release` : configure le processus `web` Scalingo.
- `Dockerfile` : construit le binaire FrankenPHP utilisé par les releases.
- `.github/workflows/release.yml` : construit et publie le binaire lorsqu’un tag `v*` est poussé et que le `Dockerfile` a changé.

## Runtime et extensions

Le runtime publié est :

- Linux `x86_64` / amd64, basé sur glibc ;
- PHP 8.5 ;
- support Caddy/FrankenPHP en mode classique.

### Versions verrouillées

Ces versions sont fixées volontairement dans le `Dockerfile`. Le build échoue si le binaire produit ne les respecte pas.

| Composant | Version | Où la changer | Pourquoi elle est verrouillée |
|---|---|---|---|
| Image builder | `dunglas/frankenphp:static-builder-gnu-1.14.2` | `ARG FRANKENPHP_BUILDER_TAG` | L’image upstream change sa chaîne de build entre versions (passage à `spc craft` en 1.14). Sans version fixée, une release peut produire un binaire différent à code identique. |
| PHP | 8.5.14 | `ARG PHP_VERSION` | Branche exigée par les applications (`"php": "8.5.x"`). Le patch exact est fixé pour qu’une mise à jour de PHP modifie le `Dockerfile` et déclenche donc le build au tag suivant. |
| `ext-mongodb` | 2.1.16 | `ARG MONGODB_VERSION` | Le serveur MongoDB de production est en 4.0. La branche 2.1 embarque libmongoc 1.30, qui accepte MongoDB 4.0. À partir de 2.2, libmongoc refuse la connexion aux serveurs < 4.2 ; à partir de 2.6, aux serveurs < 4.4. |
| OpenSSL | 3.5.10 (LTS) | `ARG OPENSSL_VERSION` | static-php-cli télécharge désormais OpenSSL 4.x par défaut, que libmongoc 1.30 (`ext-mongodb` 2.1) ne prend pas en charge. La 3.5 est la branche LTS d’OpenSSL 3. |

`bin/compile` contrôle aussi au déploiement que le binaire embarque PHP 8.5 et `ext-mongodb` 2.1.16. Changer `MONGODB_VERSION` impose donc de mettre à jour ce contrôle et le `composer.json` des applications (`ext-mongodb`).

Pour passer à `ext-mongodb` ≥ 2.2 et OpenSSL 4, il faut d’abord monter le serveur MongoDB de production en 4.4 ou plus.

Extensions PHP compilées dans le binaire :

```text
ctype curl dom exif fileinfo filter gd iconv imagick intl libxml mbstring
mysqli openssl opcache pdo_mysql pdo_pgsql phar redis session simplexml
tokenizer xml xmlreader xmlwriter zip mongodb
```

### Build allégé

Le `craft.yml` upstream active `with-suggests`, qui compile toutes les bibliothèques et extensions « suggérées » (libssh2, c-ares, ldap, idn2, krb5, libxslt, gmp, apcu, igbinary, msgpack…). Le `Dockerfile` le désactive et liste explicitement les bibliothèques utiles, comme le faisait le builder 1.13 :

- `PHP_EXTENSION_LIBS="watcher,nghttp2,libjpeg,libwebp,freetype"` (brotli est toujours ajouté par `build-static.sh`) ;
- pas de module Caddy additionnel : Mercure, Vulcain et Brotli (`caddy-cbrotli`) ne sont pas compilés.

Conséquences par rapport au build complet upstream :

- `gd` : pas de support AVIF (JPEG, PNG, WebP, GIF, BMP et FreeType restent disponibles) ;
- `curl` : HTTP/2 mais pas HTTP/3, ni SFTP/SCP, ni noms de domaine internationalisés (IDN) ;
- Caddy : pas de hub Mercure, pas de Vulcain, compression `zstd` et `gzip` uniquement (pas de `br`).

libaom reste compilée : ImageMagick en a besoin via libheif.

Pour réactiver un de ces éléments, l’ajouter à `PHP_EXTENSION_LIBS` ou à `SPC_CMD_VAR_FRANKENPHP_XCADDY_MODULES` dans le `Dockerfile`.

`json` est intégré à PHP 8.5 et ne nécessite pas d’être compilé séparément.

La configuration de production d’OPcache est installée automatiquement :

```ini
opcache.enable = 1
opcache.memory_consumption = 192
opcache.max_accelerated_files = 20000
opcache.interned_strings_buffer = 16
opcache.validate_timestamps = 0
opcache.save_comments = 1
```

Le fichier est installé dans `/app/.frankenphp/php.ini` et sélectionné au démarrage via `PHPRC`.

## PHP en ligne de commande

`bin/compile` installe `bin/php`, un wrapper vers `frankenphp php-cli`, et `.profile.d/frankenphp.sh`, qui ajoute `/app/bin` au `PATH` de tous les conteneurs (web, postdeploy, one-off, cron). Les scripts qui commencent par `#!/usr/bin/env php`, comme `bin/console`, fonctionnent donc directement, y compris sur la stack scalingo-26, qui ne met plus `/app/bin` dans le `PATH` par défaut :

```bash
scalingo --app mon-app run bin/console about
```


## Construire le runtime

Prérequis : Docker avec BuildKit et un accès réseau.

En local, un token GitHub est recommandé pour éviter les limites de téléchargement lors de la récupération des sources :

```sh
export GITHUB_TOKEN=<github-token>
docker build \
  --platform linux/amd64 \
  --secret id=github-token,env=GITHUB_TOKEN \
  --file Dockerfile \
  --tag frankenphp-runtime .
```

Extraire ensuite le binaire :

```sh
docker create --name frankenphp-runtime-tmp frankenphp-runtime
docker cp frankenphp-runtime-tmp:/frankenphp-linux-x86_64 ./frankenphp-linux-x86_64
docker rm frankenphp-runtime-tmp

chmod +x ./frankenphp-linux-x86_64
./frankenphp-linux-x86_64 php-cli -r 'echo PHP_VERSION, " mongodb=", phpversion("mongodb"), " ", OPENSSL_VERSION_TEXT, PHP_EOL;'
sha256sum ./frankenphp-linux-x86_64 > ./frankenphp-linux-x86_64.sha256
```

Depuis FrankenPHP 1.14, `build-static.sh` lit ses options de téléchargement dans `craft.yml` (`spc craft`) et ignore `SPC_OPT_DOWNLOAD_ARGS`. Le `Dockerfile` ajoute donc les sources de `ext-mongodb` et d’OpenSSL (arguments `MONGODB_VERSION` et `OPENSSL_VERSION`) dans `download-options.custom-url` de `craft.yml`. Il fait ensuite échouer le build si le binaire produit n’embarque pas PHP 8.5, ces versions de `mongodb` et d’OpenSSL, et `pdo_pgsql`. Avant de monter `FRANKENPHP_BUILDER_TAG`, vérifier que ce mécanisme est toujours valable.

Le workflow GitHub Actions effectue automatiquement ces étapes et publie les deux fichiers lorsqu’un tag `v*` est poussé. Il utilise le `GITHUB_TOKEN` fourni automatiquement par GitHub Actions.

Le build dure environ une demi-heure. Il n’est donc lancé que si le `Dockerfile` a changé depuis le tag précédent :

- une modification de `bin/compile`, `bin/release` ou du README ne nécessite **ni tag ni release** : Scalingo lit le buildpack directement sur `main`. Il suffit de pousser sur `main` ;
- un tag poussé sans changement du `Dockerfile` ne produit pas de binaire. Les applications restent sur la dernière release qui en a un ;
- pour un correctif PHP (par exemple 8.5.14 → 8.5.15) : changer `ARG PHP_VERSION` dans le `Dockerfile`, commiter, puis pousser un nouveau tag. Les versions publiées sont listées sur <https://www.php.net/releases/> ;
- pour reconstruire un tag existant sans modifier le `Dockerfile` (par exemple pour récupérer des correctifs de sécurité des bibliothèques, qui ne sont pas verrouillées), lancer le workflow à la main (*Actions → Release FrankenPHP runtime → Run workflow*) en indiquant le tag.

## Utiliser le buildpack sur Scalingo

Publier ce dépôt sur GitHub, puis publier le binaire et son fichier SHA-256 dans une release GitHub. Configurer ensuite l’application Scalingo :

```sh
scalingo --app <app> env-set \
  BUILDPACK_URL=https://github.com/<org>/scalingo-frankenphp-buildpack.git \
  FRANKENPHP_BINARY_URL=https://github.com/<org>/scalingo-frankenphp-buildpack/releases/download/v<version>/frankenphp-linux-x86_64 \
  FRANKENPHP_BINARY_SHA256=<sha256-du-binaire>
```

L’application doit fournir un `Caddyfile` à sa racine. Le processus `web` est lancé avec :

```text
bin/frankenphp run --config Caddyfile
```

Le `Caddyfile` doit écouter sur le port fourni par Scalingo, généralement `$PORT`.

Si un `composer.json` est présent, le buildpack exécute :

- `composer install --no-dev` ;
- génération de l’autoload optimisé et classmap authoritative ;
- `composer check-platform-reqs`.

Le projet peut fournir des fichiers de configuration PHP supplémentaires via `extra.paas.php-includes` :

```json
{
  "extra": {
    "paas": {
      "php-includes": [
        "./docker/config/php/php-prod.ini"
      ]
    }
  }
}
```

Ces fichiers sont ajoutés après la configuration par défaut du buildpack, dans l’ordre indiqué. En cas de directive répétée, la dernière valeur lue est donc prioritaire.

Les valeurs par défaut du processus web sont :

```text
FRANKENPHP_NUM_THREADS=2
FRANKENPHP_MAX_THREADS=4
```

Elles peuvent être modifiées dans les variables d’environnement Scalingo.
