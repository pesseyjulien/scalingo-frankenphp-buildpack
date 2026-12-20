# FrankenPHP buildpack pour Scalingo

Ce dépôt fournit un buildpack Scalingo qui installe une version précompilée de FrankenPHP dans l’application.
Le code de l’application reste dans le répertoire de build Scalingo : il n’est pas intégré au binaire FrankenPHP.

## Contenu du buildpack

- `bin/detect` : active le buildpack lorsqu’un `composer.json` est présent.
- `bin/compile` : télécharge le binaire FrankenPHP, vérifie éventuellement son SHA-256 et installe les dépendances Composer de production.
- `bin/release` : configure le processus `web` Scalingo.
- `Dockerfile` : construit le binaire FrankenPHP utilisé par les releases.
- `.github/workflows/release.yml` : construit et publie le binaire lorsqu’un tag `v*` est poussé.

## Runtime et extensions

Le runtime publié est :

- Linux `x86_64` / amd64 ;
- basé sur glibc, avec l’image officielle `dunglas/frankenphp:static-builder-gnu-1.14.2` (version épinglée via l’argument `FRANKENPHP_BUILDER_TAG` du `Dockerfile`) ;
- PHP 8.5 ;
- extension `mongodb` 2.1.16 (dernière branche compatible MongoDB 4.0 : les versions 2.2+ exigent MongoDB 4.2+, et 2.6+ exige 4.4+) ;
- support Caddy/FrankenPHP en mode classique.

Extensions PHP compilées dans le binaire :

```text
ctype curl dom exif fileinfo filter gd iconv imagick intl libxml mbstring
mysqli openssl opcache pdo_mysql phar redis session simplexml tokenizer
xml xmlreader xmlwriter zip mongodb
```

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
./frankenphp-linux-x86_64 php-cli -r 'echo PHP_VERSION, " ", phpversion("mongodb"), PHP_EOL;'
sha256sum ./frankenphp-linux-x86_64 > ./frankenphp-linux-x86_64.sha256
```

Depuis FrankenPHP 1.14, `build-static.sh` lit ses options de téléchargement dans `craft.yml` (`spc craft`) et ignore `SPC_OPT_DOWNLOAD_ARGS`. Le `Dockerfile` ajoute donc la source de `ext-mongodb` (argument `MONGODB_VERSION`) dans `download-options.custom-url` de `craft.yml`, puis fait échouer le build si le binaire produit n’embarque pas PHP 8.5 et cette version de `mongodb`. Avant de monter `FRANKENPHP_BUILDER_TAG`, vérifier que ce mécanisme est toujours valable.

Le workflow GitHub Actions effectue automatiquement ces étapes et publie les deux fichiers lorsqu’un tag `v*` est poussé. Il utilise le `GITHUB_TOKEN` fourni automatiquement par GitHub Actions.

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
