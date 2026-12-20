# syntax=docker/dockerfile:1

ARG FRANKENPHP_BUILD_PLATFORM=linux/amd64
# Pin the builder: upstream changes its build pipeline between releases
# (1.14 moved from `spc download` + SPC_OPT_DOWNLOAD_ARGS to `spc craft` + craft.yml).
ARG FRANKENPHP_BUILDER_TAG=static-builder-gnu-1.14.2
ARG MONGODB_VERSION=2.1.16
FROM --platform=${FRANKENPHP_BUILD_PLATFORM} dunglas/frankenphp:${FRANKENPHP_BUILDER_TAG} AS builder
ARG MONGODB_VERSION

WORKDIR /go/src/app

# CentOS 7 does not ship re2c in its standard repositories. static-php-cli's
# doctor requires it before the build starts, so enable EPEL explicitly.
RUN yum install -y epel-release && \
    yum install -y re2c && \
    yum clean all && \
    rm -rf /var/cache/yum

# Since FrankenPHP 1.14, build-static.sh reads its download options from
# craft.yml and ignores SPC_OPT_DOWNLOAD_ARGS: pin ext-mongodb there.
RUN grep -q '^download-options:$' craft.yml && \
    sed -i "/^download-options:\$/a\\  custom-url:\n    - \"ext-mongodb:https://github.com/mongodb/mongo-php-driver/releases/download/${MONGODB_VERSION}/mongodb-${MONGODB_VERSION}.tgz\"" craft.yml && \
    grep -q "mongodb-${MONGODB_VERSION}.tgz" craft.yml

RUN --mount=type=secret,id=github-token \
    GITHUB_TOKEN="$(if [ -r /run/secrets/github-token ]; then cat /run/secrets/github-token; fi)" \
    CLEAN=1 \
    PHP_VERSION=8.5 \
    PHP_EXTENSIONS="ctype,curl,dom,exif,fileinfo,filter,gd,iconv,imagick,intl,libxml,mbstring,mysqli,openssl,opcache,pdo_mysql,redis,session,simplexml,tokenizer,xml,xmlreader,xmlwriter,zip,phar,mongodb" \
    ./build-static.sh

# Fail the release instead of publishing a runtime the buildpack would reject.
RUN set -eu; \
    actual="$(./dist/frankenphp-linux-x86_64 php-cli -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION, " ", phpversion("mongodb");')"; \
    echo "Built runtime: PHP ${actual% *}, ext-mongodb ${actual#* }"; \
    [ "$actual" = "8.5 ${MONGODB_VERSION}" ] || { echo "Expected PHP 8.5 with ext-mongodb ${MONGODB_VERSION}." >&2; exit 1; }

FROM scratch

COPY --from=builder /go/src/app/dist/frankenphp-linux-x86_64 /frankenphp-linux-x86_64
