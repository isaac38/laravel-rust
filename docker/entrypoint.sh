#!/bin/sh
# Entrypoint de producción.
#
#   sin argumentos      -> (opcional) migra y sirve la aplicación
#   con argumentos      -> se pasan al binario: `queue:work`, `schedule:run`, `migrate --force`, ...
set -eu

cd /app

if [ "$#" -gt 0 ]; then
    exec ./server "$@"
fi

if [ "${RUN_MIGRATIONS:-false}" = "true" ]; then
    echo ">> Ejecutando migraciones..."
    ./server migrate --force
fi

exec ./server
