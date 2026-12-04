#!/bin/sh
set -eu

cd /app

if [ ! -f Cargo.toml ]; then
    # Sin proyecto solo se permiten comandos para crearlo (`laravel new`) o inspeccionar el contenedor.
    case "${1:-}" in
        laravel|sh|bash|cargo|npm|npx) ;;
        *)
            cat <<'MSG'
No hay ninguna aplicación Laravel Rust en /app (falta Cargo.toml).

Crea una con:
    docker compose run --rm app laravel new --rust <nombre>

o copia/clona tu proyecto en este directorio y vuelve a ejecutar `docker compose up`.
MSG
            exit 1
            ;;
    esac
fi

# Asegura el .env a partir de .env.example si todavía no existe.
if [ -f Cargo.toml ] && [ ! -f .env ] && [ -f .env.example ]; then
    cp .env.example .env
fi

# Instala las dependencias de Node la primera vez (o si node_modules se creó en otra plataforma).
if [ -f package.json ] && [ ! -f node_modules/.package-lock.json ]; then
    echo ">> Instalando dependencias de Node..."
    npm install
fi

exec "$@"
