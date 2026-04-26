#!/usr/bin/env bash
# Vaultwarden riscv64 deployment script
# Usage: scp all release assets to /tmp/, then run this script on the target device.
#
# Expected files in /tmp/:
#   vaultwarden         — static riscv64 binary
#   web-vault.tar.gz    — Web Vault assets
#   Dockerfile.runtime  — Runtime Dockerfile
#
# Environment variables (override as needed):
#   DATA_DIR     — data directory (default: /opt/vaultwarden/data)
#   WV_DIR       — web vault directory (default: /opt/vaultwarden/web-vault)
#   PORT         — localhost port (default: 8000)
#   DOMAIN       — external HTTPS URL (required for WebAuthn)
#   ADMIN_TOKEN  — Argon2 PHC hash (required)
#   SIGNUPS      — allow public signups (default: false)

set -euo pipefail

DATA_DIR="${DATA_DIR:-/opt/vaultwarden/data}"
WV_DIR="${WV_DIR:-/opt/vaultwarden/web-vault}"
PORT="${PORT:-8000}"
DOMAIN="${DOMAIN:-}"
ADMIN_TOKEN="${ADMIN_TOKEN:-}"
SIGNUPS="${SIGNUPS:-false}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

# ── Preflight checks ──────────────────────────────────────────
info "Preflight checks..."

[ -f /tmp/vaultwarden ]   || error "/tmp/vaultwarden not found"
[ -f /tmp/web-vault.tar.gz ] || error "/tmp/web-vault.tar.gz not found"
command -v docker >/dev/null || error "docker not found"

file /tmp/vaultwarden | grep -q 'RISC-V' \
  || error "/tmp/vaultwarden is not a RISC-V binary"
file /tmp/vaultwarden | grep -q 'statically linked' \
  || warn "Binary is not statically linked"

[ -n "$ADMIN_TOKEN" ] \
  || warn "ADMIN_TOKEN not set. Use: export ADMIN_TOKEN=\$(vaultwarden hash)"

# ── Prepare directories ───────────────────────────────────────
info "Preparing directories..."
sudo mkdir -p "$DATA_DIR"
sudo mkdir -p "$WV_DIR"

# ── Extract Web Vault ─────────────────────────────────────────
info "Extracting Web Vault..."
sudo tar -xzf /tmp/web-vault.tar.gz -C "$WV_DIR"

# ── Build Docker image ────────────────────────────────────────
info "Building Docker image..."
IMAGE_DIR=$(mktemp -d)
cp /tmp/vaultwarden "$IMAGE_DIR/vaultwarden"
chmod +x "$IMAGE_DIR/vaultwarden"

if [ -f /tmp/Dockerfile.runtime ]; then
  cp /tmp/Dockerfile.runtime "$IMAGE_DIR/Dockerfile"
else
  cat > "$IMAGE_DIR/Dockerfile" << 'DOCKERFILE'
FROM riscv64/debian:trixie-slim
RUN apt-get update && apt-get install -y \
    ca-certificates sqlite3 \
    && rm -rf /var/lib/apt/lists/*
COPY vaultwarden /usr/local/bin/vaultwarden
ENV ROCKET_ADDRESS=0.0.0.0
ENV ROCKET_PORT=80
ENV DATA_FOLDER=/data
ENV DATABASE_URL=/data/db.sqlite3
VOLUME ["/data"]
EXPOSE 80
CMD ["/usr/local/bin/vaultwarden"]
DOCKERFILE
fi

cd "$IMAGE_DIR"
sudo docker build -t vaultwarden:riscv64 .
cd -
rm -rf "$IMAGE_DIR"

# ── Stop existing container ───────────────────────────────────
if sudo docker ps -a --format '{{.Names}}' | grep -q '^vaultwarden$'; then
  info "Stopping existing container..."
  sudo docker rm -f vaultwarden
fi

# ── Start container ───────────────────────────────────────────
info "Starting Vaultwarden..."
DOCKER_ARGS=(
  --name vaultwarden
  --restart unless-stopped
  -v "$DATA_DIR:/data"
  -v "$WV_DIR:/web-vault"
  -p "127.0.0.1:$PORT:80"
  -e "SIGNUPS_ALLOWED=$SIGNUPS"
  -e "WEB_VAULT_FOLDER=/web-vault"
)

[ -n "$DOMAIN" ]      && DOCKER_ARGS+=(-e "DOMAIN=$DOMAIN")
[ -n "$ADMIN_TOKEN" ] && DOCKER_ARGS+=(-e "ADMIN_TOKEN=$ADMIN_TOKEN")

sudo docker run -d "${DOCKER_ARGS[@]}" vaultwarden:riscv64

# ── Verify ────────────────────────────────────────────────────
info "Waiting for startup..."
sleep 3

if sudo docker ps --format '{{.Names}}' | grep -q '^vaultwarden$'; then
  HTTP_CODE=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/" 2>/dev/null || echo "000")
  if [ "$HTTP_CODE" = "200" ]; then
    info "Vaultwarden is running on http://127.0.0.1:$PORT"
    [ -n "$DOMAIN" ] && info "Configure Tailscale: sudo tailscale serve --bg http://127.0.0.1:$PORT"
    [ -z "$DOMAIN" ] && warn "DOMAIN not set. WebAuthn/passkey will not work."
    [ -z "$ADMIN_TOKEN" ] && warn "ADMIN_TOKEN not set. Admin panel is insecure."
  else
    error "Container is running but HTTP returned $HTTP_CODE. Check: sudo docker logs vaultwarden"
  fi
else
  error "Container failed to start. Check: sudo docker logs vaultwarden"
fi
