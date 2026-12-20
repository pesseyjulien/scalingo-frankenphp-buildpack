# syntax=docker/dockerfile:1

ARG FRANKENPHP_BUILD_PLATFORM=linux/amd64
# Pin the builder: upstream changes its build pipeline between releases
# (1.14 moved from `spc download` + SPC_OPT_DOWNLOAD_ARGS to `spc craft` + craft.yml).
ARG FRANKENPHP_BUILDER_TAG=static-builder-gnu-1.14.2
# Exact PHP patch: bumping it changes the Dockerfile, so the next tag rebuilds.
ARG PHP_VERSION=8.5.14
ARG MONGODB_VERSION=2.1.16
# static-php-cli now fetches OpenSSL 4.x by default; ext-mongodb 2.1 bundles
# libmongoc 1.30, which predates OpenSSL 4. Stay on the OpenSSL 3.5 LTS branch.
ARG OPENSSL_VERSION=3.5.10
FROM --platform=${FRANKENPHP_BUILD_PLATFORM} dunglas/frankenphp:${FRANKENPHP_BUILDER_TAG} AS builder
ARG PHP_VERSION
ARG MONGODB_VERSION
ARG OPENSSL_VERSION

WORKDIR /go/src/app

# CentOS 7 does not ship re2c in its standard repositories. static-php-cli's
# doctor requires it before the build starts, so enable EPEL explicitly.
RUN yum install -y epel-release && \
    yum install -y re2c && \
    yum clean all && \
    rm -rf /var/cache/yum

# Since FrankenPHP 1.14, build-static.sh reads its download options from
# craft.yml and ignores SPC_OPT_DOWNLOAD_ARGS: pin ext-mongodb and OpenSSL there.
RUN grep -q '^download-options:$' craft.yml && \
    sed -i "/^download-options:\$/a\\  custom-url:\n    - \"ext-mongodb:https://github.com/mongodb/mongo-php-driver/releases/download/${MONGODB_VERSION}/mongodb-${MONGODB_VERSION}.tgz\"\n    - \"openssl:https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/openssl-${OPENSSL_VERSION}.tar.gz\"" craft.yml && \
    grep -q "mongodb-${MONGODB_VERSION}.tgz" craft.yml && \
    grep -q "openssl-${OPENSSL_VERSION}.tar.gz" craft.yml

# Keep the build lean (as with the 1.13 builder): upstream's craft.yml enables
# with-suggests, which pulls every suggested library (libssh2, c-ares, ldap,
# idn2, krb5, libxslt...) and extensions (apcu, igbinary, msgpack). Also drop
# the Mercure, Vulcain and Brotli Caddy modules: the apps do not use them.
# frankenphp.php strips "--with github.com/dunglas/frankenphp*" from this value,
# so it yields no extra module (an empty value would fall back to env.ini).
RUN sed -i 's/^\(  with-suggests:\).*$/\1 false/' craft.yml && \
    grep -q '^  with-suggests: false$' craft.yml && \
    sed -i 's#^\(  SPC_CMD_VAR_FRANKENPHP_XCADDY_MODULES:\).*$#\1 "--with github.com/dunglas/frankenphp/caddy"#' craft.yml && \
    grep -q '^  SPC_CMD_VAR_FRANKENPHP_XCADDY_MODULES: "--with github.com/dunglas/frankenphp/caddy"$' craft.yml

RUN --mount=type=secret,id=github-token \
    GITHUB_TOKEN="$(if [ -r /run/secrets/github-token ]; then cat /run/secrets/github-token; fi)" \
    CLEAN=1 \
    PHP_VERSION="${PHP_VERSION}" \
    PHP_EXTENSION_LIBS="watcher,nghttp2,libjpeg,libwebp,freetype" \
    PHP_EXTENSIONS="ctype,curl,dom,exif,fileinfo,filter,gd,iconv,imagick,intl,libxml,mbstring,mysqli,openssl,opcache,pdo_mysql,pdo_pgsql,redis,session,simplexml,tokenizer,xml,xmlreader,xmlwriter,zip,phar,mongodb" \
    ./build-static.sh

# Fail the release instead of publishing a runtime the buildpack would reject.
RUN set -eu; \
    actual="$(./dist/frankenphp-linux-x86_64 php-cli -r 'echo PHP_VERSION, " mongodb=", phpversion("mongodb"), " openssl=", OPENSSL_VERSION_TEXT, " pdo_pgsql=", var_export(extension_loaded("pdo_pgsql"), true);')"; \
    echo "Built runtime: PHP ${actual}"; \
    case "$actual" in \
        "${PHP_VERSION} mongodb=${MONGODB_VERSION} openssl=OpenSSL ${OPENSSL_VERSION} "*" pdo_pgsql=true") ;; \
        *) echo "Expected PHP ${PHP_VERSION}, ext-mongodb ${MONGODB_VERSION}, OpenSSL ${OPENSSL_VERSION} and pdo_pgsql." >&2; exit 1 ;; \
    esac

FROM scratch

COPY --from=builder /go/src/app/dist/frankenphp-linux-x86_64 /frankenphp-linux-x86_64
