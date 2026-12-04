# syntax=docker/dockerfile:1.7
#
# Laravel Rust: imagen de desarrollo y de producción.
#
#   docker build --target dev  -t laravel-rust:dev .
#   docker build --target prod -t laravel-rust:prod .
#
# Requisitos según la documentación (https://laravel.com/rust/docs/installation):
#   - Rust 1.99 o superior
#   - Node.js LTS (el frontend usa Inertia + React + TypeScript + Tailwind + Vite Plus)
#   - Git
#   - Laravel CLI (`laravel new`, `laravel dev`, `laravel migrate`, ...)

ARG RUST_VERSION=1.99
ARG NODE_VERSION=24
ARG DEBIAN_VERSION=bookworm

# Imagen de Node usada solo para copiar su runtime a las demás etapas.
FROM node:${NODE_VERSION}-${DEBIAN_VERSION}-slim AS node


# ------------------------------------------------------------------------------
# base: Rust + Node + Git (compartida por dev y build)
# ------------------------------------------------------------------------------
FROM rust:${RUST_VERSION}-${DEBIAN_VERSION} AS base

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        libssl-dev \
        pkg-config \
        postgresql-client \
    && rm -rf /var/lib/apt/lists/*

COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx \
    && node --version && npm --version


# ------------------------------------------------------------------------------
# dev: entorno de desarrollo con el CLI de Laravel (`laravel dev`)
# ------------------------------------------------------------------------------
FROM base AS dev

# UID/GID del host para que los archivos creados en el bind mount no queden como root.
ARG UID=1000
ARG GID=1000

RUN (getent group ${GID} >/dev/null || groupadd --gid ${GID} app) \
    && useradd --uid ${UID} --gid ${GID} --create-home --shell /bin/bash app \
    && mkdir -p /app /home/app/.cargo /home/app/target \
    && chown -R ${UID}:${GID} /app /home/app

USER app
WORKDIR /app

# El toolchain de Rust vive en /usr/local/rustup (solo lectura para `app`);
# el registry y los binarios de cargo van al HOME del usuario.
ENV CARGO_HOME=/home/app/.cargo \
    CARGO_TARGET_DIR=/home/app/target \
    PATH=/home/app/.laravel/bin:/home/app/.cargo/bin:/usr/local/cargo/bin:${PATH} \
    SERVER_HOST=0.0.0.0 \
    SERVER_PORT=8000

# Laravel CLI: se instala en ~/.laravel/bin (el PATH ya se configura arriba).
RUN curl -fsSL https://laravel.com/install.sh | LARAVEL_CLI_NO_MODIFY_PATH=1 sh \
    && laravel --version

COPY --chmod=0755 docker/dev-entrypoint.sh /usr/local/bin/dev-entrypoint

EXPOSE 8000 5173

ENTRYPOINT ["dev-entrypoint"]
CMD ["laravel", "dev"]


# ------------------------------------------------------------------------------
# build: compila el frontend y el binario en modo release
# ------------------------------------------------------------------------------
FROM base AS build

WORKDIR /build
COPY . .

# Nombre del binario = `name` de [package] en Cargo.toml (puede forzarse con --build-arg APP_BIN=...).
ARG APP_BIN=

# Frontend (genera public/build). Va antes de cargo porque el binario no lo embebe,
# pero así un fallo del frontend se detecta pronto.
RUN --mount=type=cache,target=/root/.npm \
    npm ci \
    && npm run build

# Binario release. Los caches de cargo (registry, build-dir de .cargo/config.toml y target/) no entran en la
# imagen, por eso el binario se copia fuera de target/.
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/usr/local/cargo/git \
    --mount=type=cache,target=/usr/local/cargo/build \
    --mount=type=cache,target=/build/target \
    set -eu; \
    bin="${APP_BIN:-$(sed -n '/^\[package\]/,/^\[/{s/^name[[:space:]]*=[[:space:]]*"\(.*\)"/\1/p}' Cargo.toml | head -n1)}"; \
    test -n "$bin" || { echo "No se pudo determinar el nombre del binario"; exit 1; }; \
    cargo build --release; \
    mkdir -p /out/storage/app /out/storage/logs; \
    cp "target/release/$bin" /out/server; \
    cp -r public resources /out/; \
    if [ -d storage ]; then cp -r storage/. /out/storage/; fi; \
    if [ -d bootstrap/ssr ]; then mkdir -p /out/bootstrap && cp -r bootstrap/ssr /out/bootstrap/; fi


# ------------------------------------------------------------------------------
# prod: imagen final mínima con el binario, public/, resources/ y storage/
# ------------------------------------------------------------------------------
FROM debian:${DEBIAN_VERSION}-slim AS prod

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl tini \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 10001 --user-group --no-create-home --shell /usr/sbin/nologin app

WORKDIR /app
COPY --from=build --chown=app:app /out/ /app/
COPY --chmod=0755 docker/entrypoint.sh /usr/local/bin/entrypoint

# Producción: sin debug y escuchando en todas las interfaces (ver "Running the server").
# APP_KEY, APP_URL y DATABASE_URL deben llegar por variables de entorno.
ENV APP_ENV=production \
    APP_DEBUG=false \
    SERVER_HOST=0.0.0.0 \
    SERVER_PORT=8000 \
    APP_BASE_PATH=/app

USER app
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD curl -fsS "http://127.0.0.1:${SERVER_PORT}/up" || exit 1

# tini reenvía SIGTERM para el apagado ordenado (SERVER_SHUTDOWN_TIMEOUT).
ENTRYPOINT ["/usr/bin/tini", "--", "entrypoint"]
CMD []
