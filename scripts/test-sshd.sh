#!/usr/bin/env bash
# scripts/test-sshd.sh
#
# Manage MyTunnel's local sshd test service.
#
# Usage:
#   scripts/test-sshd.sh up       # Start the containers and wait for a healthy sshd
#   scripts/test-sshd.sh down     # Stop the containers and remove their volumes
#   scripts/test-sshd.sh logs     # Follow the sshd log
#   scripts/test-sshd.sh smoke    # Verify login by running a command over SSH
#   scripts/test-sshd.sh status   # Show Compose service status

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

COMPOSE_FILE="docker-compose.test.yml"
KEY_FILE="Tests/Fixtures/ssh-keys/tester_ed25519"
KNOWN_HOSTS="Tests/Fixtures/known_hosts"
SSH_USER="tester"
SSH_HOST="127.0.0.1"
SSH_PORT="2222"

need_docker() {
  if ! command -v docker >/dev/null 2>&1; then
    echo "❌ Docker is not installed. Install Docker Desktop for Mac: https://www.docker.com/products/docker-desktop/"
    exit 127
  fi
  if ! docker info >/dev/null 2>&1; then
    echo "❌ The Docker daemon is not running. Start Docker Desktop and try again."
    exit 1
  fi
}

cmd_up() {
  need_docker
  echo "▶️  Starting mytunnel-test stack..."
  docker compose -f "$COMPOSE_FILE" up -d
  echo "⏳ Waiting for sshd to become healthy..."
  for i in $(seq 1 30); do
    status=$(docker inspect --format='{{.State.Health.Status}}' mytunnel-test-sshd 2>/dev/null || echo "starting")
    if [ "$status" = "healthy" ]; then
      echo "✅ sshd healthy after ${i}s"
      return 0
    fi
    sleep 1
  done
  echo "❌ sshd did not become healthy in 30s"
  docker compose -f "$COMPOSE_FILE" logs sshd | tail -50
  exit 1
}

cmd_down() {
  need_docker
  echo "⏹  Stopping mytunnel-test stack..."
  docker compose -f "$COMPOSE_FILE" down -v --remove-orphans
}

cmd_logs() {
  need_docker
  docker compose -f "$COMPOSE_FILE" logs -f sshd
}

cmd_status() {
  need_docker
  docker compose -f "$COMPOSE_FILE" ps
}

cmd_smoke() {
  need_docker
  echo "🔥 Smoke test: ssh ${SSH_USER}@${SSH_HOST}:${SSH_PORT}"
  chmod 600 "$KEY_FILE"
  output=$(ssh \
    -p "$SSH_PORT" \
    -i "$KEY_FILE" \
    -o "UserKnownHostsFile=$KNOWN_HOSTS" \
    -o "IdentitiesOnly=yes" \
    -o "StrictHostKeyChecking=yes" \
    -o "ConnectTimeout=5" \
    -o "PasswordAuthentication=no" \
    "$SSH_USER@$SSH_HOST" \
    "echo hello-from-mytunnel-test && whoami && uname -sr")
  echo "$output"
  if echo "$output" | grep -q "hello-from-mytunnel-test"; then
    echo "✅ Smoke passed."
  else
    echo "❌ Smoke failed."
    exit 1
  fi
}

usage() {
  cat <<EOF
Usage: $0 <command>

Commands:
  up        Start sshd + target-http containers (wait until healthy)
  down      Stop & remove containers, networks, volumes
  logs      Tail sshd logs
  status    Show compose service status
  smoke     ssh into sshd container, expect "hello-from-mytunnel-test"
EOF
}

case "${1:-}" in
  up)     cmd_up ;;
  down)   cmd_down ;;
  logs)   cmd_logs ;;
  status) cmd_status ;;
  smoke)  cmd_smoke ;;
  *)      usage; exit 2 ;;
esac
