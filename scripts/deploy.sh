#!/usr/bin/env bash
# Pulls the athena-ex web + runner images from GHCR, packs them into
# tarballs, ships them to a server with no outbound internet access over
# SSH (password auth), loads them there, and restarts only the app
# containers and ephemeral SQL services, using the checked-out Compose/config files.
# postgres/minio/minio-init are never touched – they hold production data
# and don't need to change on an app redeploy.
#
# Usage:
#   ./scripts/deploy.sh <ssh_host> <ssh_user> <ssh_password> \
#     [--version vX.Y.Z] [--image-os u22|u24]
#
#   --version    image tag before the -<image_os> suffix, e.g. "v0.17.0"
#                (default: latest)
#   --image-os   u22 or u24, must match the target host's IMAGE_OS in .env
#                (default: u22)
#
# Requires locally: docker, sshpass, ssh, scp.
# Requires on the server: docker, docker compose, a ~/athena directory with
# docker-compose.prod.yml + .env already in place (see README.md).
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PROJECT_DIR=$(dirname -- "$SCRIPT_DIR")

usage() {
  echo "Usage: $0 <ssh_host> <ssh_user> <ssh_password> [--version vX.Y.Z] [--image-os u22|u24]" >&2
  exit 1
}

if [[ $# -lt 3 ]]; then
  usage
fi

SSH_HOST=$1
SSH_USER=$2
SSH_PASSWORD=$3
shift 3

VERSION="latest"
IMAGE_OS="u22"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION=$2
      shift 2
      ;;
    --image-os)
      IMAGE_OS=$2
      shift 2
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage
      ;;
  esac
done

if [[ "$IMAGE_OS" != "u22" && "$IMAGE_OS" != "u24" ]]; then
  echo "--image-os must be u22 or u24, got: $IMAGE_OS" >&2
  exit 1
fi

if ! command -v sshpass >/dev/null 2>&1; then
  echo "sshpass is required (password-based non-interactive ssh/scp). Install it and re-run." >&2
  echo "Note: key-based auth would be safer than passing a password on the command line –" >&2
  echo "consider switching once this is working." >&2
  exit 1
fi

GHCR_OWNER="shekshuev"
REMOTE_DIR="athena"
VARIANTS=(web runner-db runner-compiled runner-script runner-jvm runner-dotnet)
# Only these get stopped/recreated. postgres, minio, minio-init are
# deliberately excluded – they're not part of this list.
APP_SERVICES=(athena_web athena_runner_db athena_runner_compiled athena_runner_script athena_runner_jvm athena_runner_dotnet athena_runner_pg)
SQL_SERVICES=(athena_runner_mysql athena_runner_clickhouse)
SQL_IMAGES=(mariadb:11.4 clickhouse/clickhouse-server:25.8 postgres:16-alpine)

TAG="${VERSION}-${IMAGE_OS}"
LATEST_TAG="latest-${IMAGE_OS}"

WORKDIR=$(mktemp -d)
trap 'rm -rf "$WORKDIR"' EXIT

export SSHPASS="$SSH_PASSWORD"
SSH_OPTS=(-o StrictHostKeyChecking=accept-new -o BatchMode=no)
ssh() { sshpass -e ssh "${SSH_OPTS[@]}" "${SSH_USER}@${SSH_HOST}" "$@"; }
scp() { sshpass -e scp "${SSH_OPTS[@]}" "$@"; }

echo "==> Pulling images (tag: ${TAG})"
for variant in "${VARIANTS[@]}"; do
  docker pull "ghcr.io/${GHCR_OWNER}/athena-ex-${variant}:${TAG}"
done
for image in "${SQL_IMAGES[@]}"; do
  docker pull "$image"
done

echo "==> Saving images to ${WORKDIR}"
for variant in "${VARIANTS[@]}"; do
  docker save "ghcr.io/${GHCR_OWNER}/athena-ex-${variant}:${TAG}" \
    | gzip > "${WORKDIR}/athena-ex-${variant}-${TAG}.tar.gz"
done
docker save "${SQL_IMAGES[@]}" | gzip > "${WORKDIR}/athena-sql-${TAG}.tar.gz"

echo "==> Checking remote image OS and backing up deployment configuration"
ssh bash -s <<EOF
set -euo pipefail
cd ~/${REMOTE_DIR}
if ! docker compose -f docker-compose.prod.yml config --images | grep -Fxq 'ghcr.io/${GHCR_OWNER}/athena-ex-web:${LATEST_TAG}'; then
  echo 'Remote IMAGE_OS does not match --image-os ${IMAGE_OS}; deployment aborted.' >&2
  exit 1
fi
backup_dir="deployment-backups/\$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "\$backup_dir" docker/clickhouse
cp docker-compose.prod.yml "\$backup_dir/"
if [ -f docker/clickhouse/execution.xml ]; then
  cp docker/clickhouse/execution.xml "\$backup_dir/"
fi
EOF

scp "${PROJECT_DIR}/docker-compose.prod.yml" "${SSH_USER}@${SSH_HOST}:~/${REMOTE_DIR}/"
scp "${PROJECT_DIR}/docker/clickhouse/execution.xml" "${SSH_USER}@${SSH_HOST}:~/${REMOTE_DIR}/docker/clickhouse/"

echo "==> Copying tarballs to ${SSH_USER}@${SSH_HOST}:~/${REMOTE_DIR}/"
scp "${WORKDIR}"/*.tar.gz "${SSH_USER}@${SSH_HOST}:~/${REMOTE_DIR}/"

echo "==> Loading images and restarting app services on the server"
ssh bash -s <<EOF
set -euo pipefail
cd ~/${REMOTE_DIR}

docker compose -f docker-compose.prod.yml config --quiet

for f in athena-ex-*-${TAG}.tar.gz athena-sql-${TAG}.tar.gz; do
  echo "Loading \$f"
  gunzip -c "\$f" | docker load
  rm -f "\$f"
done

for variant in ${VARIANTS[@]}; do
  docker tag "ghcr.io/${GHCR_OWNER}/athena-ex-\${variant}:${TAG}" \
             "ghcr.io/${GHCR_OWNER}/athena-ex-\${variant}:${LATEST_TAG}"
done

docker compose -f docker-compose.prod.yml up -d --no-deps --wait --wait-timeout 180 \
  ${SQL_SERVICES[@]}

docker compose -f docker-compose.prod.yml up -d --no-deps --force-recreate \
  ${APP_SERVICES[@]}

echo "---"
docker compose -f docker-compose.prod.yml ps ${APP_SERVICES[@]}
EOF

echo "==> Done. Tailing athena_web logs (Ctrl+C to stop watching, containers keep running):"
ssh "docker logs -f --tail 50 athena_web"
