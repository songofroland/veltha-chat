#!/usr/bin/env bash
###############################################################################
# Clanker9000 VM startup script (runs as root on every boot; idempotent).
# Config comes from instance metadata; secrets from Secret Manager.
# Re-run after populating OAuth/Firecrawl secrets:
#   sudo google_metadata_script_runner startup
###############################################################################
set -euo pipefail

META="http://metadata.google.internal/computeMetadata/v1"
mh() { curl -fsS -H "Metadata-Flavor: Google" "$META/$1"; }

PROJECT_ID="$(mh project/project-id)"
ASSET_BUCKET="$(mh instance/attributes/asset-bucket)"
APP_DOMAIN="$(mh instance/attributes/app-domain)"
ALLOWED_DOMAIN="$(mh instance/attributes/allowed-domain)"
APP_TITLE="$(mh instance/attributes/app-title)"
SECRET_PREFIX="$(mh instance/attributes/secret-prefix)"

APP_DIR=/opt/clanker9000
DATA_DIR="$APP_DIR/data"
COMPOSE_DIR="$APP_DIR/compose"
DATA_DEV=/dev/disk/by-id/google-clanker-data

log() { echo "[clanker-startup] $*" >&2; }

# --- 1. swap (cushions memory spikes on the small instance) -----------------
if ! swapon --show | grep -q /swapfile; then
  log "creating 2G swap"
  fallocate -l 2G /swapfile || dd if=/dev/zero of=/swapfile bs=1M count=2048
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# --- 2. base packages, Docker, gcloud, unattended security upgrades ---------
export DEBIAN_FRONTEND=noninteractive
if ! command -v docker >/dev/null 2>&1; then
  log "installing docker"
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg jq unattended-upgrades
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
fi

if ! command -v gcloud >/dev/null 2>&1; then
  log "installing gcloud cli"
  curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg
  echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
    > /etc/apt/sources.list.d/google-cloud-sdk.list
  apt-get update -y
  apt-get install -y google-cloud-cli
fi

# --- 3. mount the persistent data disk --------------------------------------
mkdir -p "$DATA_DIR"
if ! blkid "$DATA_DEV" >/dev/null 2>&1; then
  log "formatting data disk"
  mkfs.ext4 -m 0 -F -E lazy_itable_init=0,lazy_journal_init=0,discard "$DATA_DEV"
fi
grep -q "$DATA_DIR" /etc/fstab || echo "$DATA_DEV $DATA_DIR ext4 discard,defaults,nofail 0 2" >> /etc/fstab
mount -a

# --- 4. relocate /var/lib/containerd onto the persistent disk ---------------
# Docker 25+ uses the containerd image store, which writes image layers to
# /var/lib/containerd regardless of Docker's data-root setting. Without this
# bind-mount, image pulls fill the 20G boot disk. The fstab entry survives
# VM rebuilds and reboots.
CONTAINERD_DATA="$DATA_DIR/containerd"
if ! mountpoint -q /var/lib/containerd; then
  log "relocating /var/lib/containerd onto the data disk"
  systemctl stop docker.socket docker containerd || true
  if [ ! -d "$CONTAINERD_DATA" ]; then
    mv /var/lib/containerd "$CONTAINERD_DATA"
  else
    rm -rf /var/lib/containerd
  fi
  mkdir -p /var/lib/containerd
  mount --bind "$CONTAINERD_DATA" /var/lib/containerd
  grep -q "$CONTAINERD_DATA /var/lib/containerd" /etc/fstab \
    || echo "$CONTAINERD_DATA /var/lib/containerd none bind 0 0" >> /etc/fstab
  systemctl start containerd docker
fi

# --- 5. put Docker's data-root on the persistent disk -----------------------
# So named volumes (mongo/meili) survive VM re-creation, with log rotation.
# Image layers are handled separately by the step 4 bind-mount (containerd
# image store ignores data-root).
mkdir -p "$DATA_DIR/docker"
if [ ! -f /etc/docker/daemon.json ]; then
  mkdir -p /etc/docker
  cat > /etc/docker/daemon.json <<EOF
{
  "data-root": "$DATA_DIR/docker",
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
  systemctl restart docker
fi

# --- 6. pull compose assets + branding from the private bucket --------------
mkdir -p "$COMPOSE_DIR" "$APP_DIR/branding"
gcloud storage rsync -r "gs://$ASSET_BUCKET/compose" "$COMPOSE_DIR"
gcloud storage rsync -r "gs://$ASSET_BUCKET/branding" "$APP_DIR/branding" || true

# --- 7. secrets: read from Secret Manager, generate the missing app ones ----
gen_value() { case "$1" in creds-iv) openssl rand -hex 16 ;; *) openssl rand -hex 32 ;; esac; }
sec_read() { gcloud secrets versions access latest --secret="$SECRET_PREFIX$1" --project="$PROJECT_ID" 2>/dev/null || true; }
sec_read_or_gen() {
  local name="$1" val
  val="$(sec_read "$name")"
  if [ -z "$val" ]; then
    val="$(gen_value "$name")"
    printf '%s' "$val" | gcloud secrets versions add "$SECRET_PREFIX$name" --data-file=- --project="$PROJECT_ID" >/dev/null
    log "generated secret $name"
  fi
  printf '%s' "$val"
}

CREDS_KEY="$(sec_read_or_gen creds-key)"
CREDS_IV="$(sec_read_or_gen creds-iv)"
JWT_SECRET="$(sec_read_or_gen jwt-secret)"
JWT_REFRESH="$(sec_read_or_gen jwt-refresh)"
MEILI_MASTER_KEY="$(sec_read_or_gen meili-master-key)"
SEARXNG_SECRET="$(sec_read_or_gen searxng-secret)"

# Provided by you after apply; empty until then (app still boots, OAuth/search
# simply inactive until you populate them and re-run this script).
GOOGLE_CLIENT_ID="$(sec_read oauth-client-id)"
GOOGLE_CLIENT_SECRET="$(sec_read oauth-client-secret)"
FIRECRAWL_API_KEY="$(sec_read firecrawl-api-key)"

# Shared org Anthropic key. If the secret is empty, fall back to user_provided
# (each user enters their own key in the UI) so the app still works.
ANTHROPIC_API_KEY="$(sec_read anthropic-api-key)"
[ -n "$ANTHROPIC_API_KEY" ] || ANTHROPIC_API_KEY="user_provided"

JINA_API_KEY="$(sec_read jina-api-key)"
OUTLINE_API_KEY="$(sec_read outline-api-key)"
OUTLINE_MCP_URL="$(sec_read outline-mcp-url)"

[ -n "$GOOGLE_CLIENT_ID" ] || log "WARNING: oauth-client-id not set yet (Google login disabled)"
[ -n "$FIRECRAWL_API_KEY" ] || log "WARNING: firecrawl-api-key not set yet (web scraping disabled)"

# --- 8. inject the SearXNG secret ------------------------------------------
if [ -f "$COMPOSE_DIR/searxng/settings.yml" ]; then
  sed -i "s|__SEARXNG_SECRET__|$SEARXNG_SECRET|g" "$COMPOSE_DIR/searxng/settings.yml"
fi

# --- 9. render the .env (root-only, never logged) ---------------------------
umask 077
cat > "$COMPOSE_DIR/.env" <<EOF
APP_TITLE=$APP_TITLE
HOST=0.0.0.0
PORT=3080
APP_DOMAIN=$APP_DOMAIN
DOMAIN_CLIENT=https://$APP_DOMAIN
DOMAIN_SERVER=https://$APP_DOMAIN
TRUST_PROXY=1

MONGO_URI=mongodb://mongodb:27017/LibreChat
MEILI_HOST=http://meilisearch:7700
MEILI_MASTER_KEY=$MEILI_MASTER_KEY
SEARCH=true

CREDS_KEY=$CREDS_KEY
CREDS_IV=$CREDS_IV
JWT_SECRET=$JWT_SECRET
JWT_REFRESH_SECRET=$JWT_REFRESH

ANTHROPIC_API_KEY=$ANTHROPIC_API_KEY

ALLOW_EMAIL_LOGIN=false
ALLOW_REGISTRATION=false
ALLOW_SOCIAL_LOGIN=true
ALLOW_SOCIAL_REGISTRATION=true
ALLOWED_DOMAINS=$ALLOWED_DOMAIN
GOOGLE_CLIENT_ID=$GOOGLE_CLIENT_ID
GOOGLE_CLIENT_SECRET=$GOOGLE_CLIENT_SECRET
GOOGLE_CALLBACK_URL=/oauth/google/callback

SEARXNG_INSTANCE_URL=http://searxng:8080
FIRECRAWL_API_KEY=$FIRECRAWL_API_KEY
JINA_API_KEY=$JINA_API_KEY

# Outline MCP (knowledge base) — native hosted MCP endpoint + bearer key
OUTLINE_API_KEY=$OUTLINE_API_KEY
OUTLINE_MCP_URL=$OUTLINE_MCP_URL

BAN_VIOLATIONS=true
LOGIN_VIOLATION_SCORE=1
REGISTRATION_VIOLATION_SCORE=1
CONFIG_PATH=/app/librechat.yaml
EOF
chmod 600 "$COMPOSE_DIR/.env"

# --- 10. bring up the stack -------------------------------------------------
cd "$COMPOSE_DIR"
docker compose pull
docker compose up -d --remove-orphans
log "done"
