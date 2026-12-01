#!/bin/bash
set -euo pipefail
if [ "$(id -u)" -ne 0 ]; then
  echo "раннер должен выполнять выкладку от root"
  exit 1
fi
root="$(cd "$(dirname "$0")/.." && pwd)"
dest=/opt/tsd-portal
test -f "$dest/.env"
test -f "$dest/certs/portal.crt"
test -f "$dest/certs/portal.key"
rm -rf "$dest/src"
mkdir -p "$dest/src" "$dest/nginx"
cp -a "$root/tsd-server/src/." "$dest/src/"
cp -a "$root/tsd-server/Dockerfile" "$dest/Dockerfile"
cp -a "$root/tsd-server/docker-compose.yml" "$dest/docker-compose.yml"
cp -a "$root/tsd-server/nginx/nginx.conf" "$dest/nginx/nginx.conf"
cd "$dest"
docker compose build portal
docker compose up -d --force-recreate --no-deps portal
for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
  if curl -fk --max-time 5 https://127.0.0.1/health | grep -q '"ok":true'; then
    echo "portal health ok"
    exit 0
  fi
  sleep 5
done
echo "портал не ответил на /health"
docker compose ps
exit 1
