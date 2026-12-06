#!/usr/bin/env bash
set -euo pipefail

DATA_ROOT="/mnt/pve/hdd-Data"          # Root for data dir
STACKS_DIR="/opt/homelab-stacks"   # docker-compose.yml files
TZ_REGION="America/Mexico_City"

# (1) install/deploy or (0) skip:
INSTALL_DOCKER=0
SETUP_FOLDERS=1
DEPLOY_ADGUARD=1
DEPLOY_JELLYFIN=1
DEPLOY_NAVIDROME=1
DEPLOY_KIWIX=1
DEPLOY_NPM=0         # Reverse proxy
DEPLOY_PENTEST_LAB=0 # Not yet

# ==============================================================================
# Helpers
# ==============================================================================
log() {
  echo -e "\n\033[1;32m[HOMELAB]\033[0m $1"
}

warn() {
  echo -e "\n\033[1;33m[WARNING]\033[0m $1"
}

die() {
  echo -e "\n\033[1;31m[ERROR]\033[0m $1" >&2
  exit 1
}

require_root() {
  if [[ "$EUID" -ne 0 ]]; then
    die "Run as root or with sudo."
  fi
}

check_prereqs() {
  mountpoint -q "$DATA_ROOT" || die "$DATA_ROOT is not mounted."

  if [[ "$INSTALL_DOCKER" -eq 0 ]]; then
    command -v docker >/dev/null 2>&1 || die "Docker is not installed (set INSTALL_DOCKER=1 to install it)."
    docker compose version >/dev/null 2>&1 || die "Docker Compose plugin is not available."
  fi
}

# Port 53 is commonly held by systemd-resolved (127.0.0.53) on Debian/Ubuntu.
# Skipped if the AdGuard container is already running (re-run case).
check_port_53() {
  if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "adguardhome"; then
    return 0
  fi

  local in_use
  in_use="$(ss -H -lntu 2>/dev/null | awk '{print $5}' | grep -E ':53$' || true)"

  if [[ -n "$in_use" ]]; then
    warn "Port 53 is already in use by:"
    echo "$in_use" >&2
    warn "AdGuard Home cannot start. If it is systemd-resolved, fix it with:"
    cat >&2 <<'HINT'

  mkdir -p /etc/systemd/resolved.conf.d
  printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/adguard.conf
  ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
  systemctl restart systemd-resolved

Then run this script again.
HINT
    return 1
  fi
}

# ==============================================================================
# 1. Folders
# ==============================================================================
setup_folders() {
  log "Creating folder structure in $DATA_ROOT and $STACKS_DIR..."
  mkdir -p \
    "$STACKS_DIR" \
    "$DATA_ROOT/media/movies" \
    "$DATA_ROOT/media/shows" \
    "$DATA_ROOT/media/youtube" \
    "$DATA_ROOT/media/music" \
    "$DATA_ROOT/books" \
    "$DATA_ROOT/kiwix" \
    "$DATA_ROOT/backups" \
    "$DATA_ROOT/apps/adguard/work" \
    "$DATA_ROOT/apps/adguard/conf" \
    "$DATA_ROOT/apps/jellyfin/config" \
    "$DATA_ROOT/apps/jellyfin/cache" \
    "$DATA_ROOT/apps/navidrome/data" \
    "$DATA_ROOT/apps/npm/data" \
    "$DATA_ROOT/apps/npm/letsencrypt"

  chmod -R 775 "$DATA_ROOT/media" "$DATA_ROOT/books" "$DATA_ROOT/kiwix" "$DATA_ROOT/backups"
}

# ==============================================================================
# 2. Docker installation
# ==============================================================================
install_docker() {
  log "Updating package lists and installing dependencies..."
  apt-get update
  apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    gnupg \
    lsb-release \
    git \
    jq \
    htop

  if ! command -v docker >/dev/null 2>&1; then
    log "Installing Docker..."
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL https://download.docker.com/linux/debian/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg

    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
      > /etc/apt/sources.list.d/docker.list

    apt-get update
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  else
    log "Docker is already installed, skipping."
  fi

  systemctl enable --now docker
}

# ==============================================================================
# 3. Services
# ==============================================================================
deploy_adguard() {
  log "Preparing AdGuard Home stack..."
  check_port_53 || die "Port 53 conflict. Resolve it and re-run."

  mkdir -p "$STACKS_DIR/adguard"
  cat > "$STACKS_DIR/adguard/docker-compose.yml" <<EOF
services:
  adguardhome:
    image: adguard/adguardhome:latest
    container_name: adguardhome
    restart: unless-stopped
    ports:
      - "53:53/tcp"
      - "53:53/udp"
      - "3000:3000/tcp"
      - "8081:80/tcp"
    volumes:
      - "$DATA_ROOT/apps/adguard/work:/opt/adguardhome/work"
      - "$DATA_ROOT/apps/adguard/conf:/opt/adguardhome/conf"
EOF
  docker compose -f "$STACKS_DIR/adguard/docker-compose.yml" up -d
}

deploy_jellyfin() {
  log "Preparing Jellyfin stack..."
  mkdir -p "$STACKS_DIR/jellyfin"
  cat > "$STACKS_DIR/jellyfin/docker-compose.yml" <<EOF
services:
  jellyfin:
    image: jellyfin/jellyfin:latest
    container_name: jellyfin
    restart: unless-stopped
    environment:
      - TZ=$TZ_REGION
    ports:
      - "8096:8096"
    volumes:
      - "$DATA_ROOT/apps/jellyfin/config:/config"
      - "$DATA_ROOT/apps/jellyfin/cache:/cache"
      - "$DATA_ROOT/media:/media"
EOF
  docker compose -f "$STACKS_DIR/jellyfin/docker-compose.yml" up -d
}

deploy_navidrome() {
  log "Preparing Navidrome stack..."
  mkdir -p "$STACKS_DIR/navidrome"
  cat > "$STACKS_DIR/navidrome/docker-compose.yml" <<EOF
services:
  navidrome:
    image: deluan/navidrome:latest
    container_name: navidrome
    restart: unless-stopped
    environment:
      ND_MUSICFOLDER: /music
      ND_DATAFOLDER: /data
      ND_LOGLEVEL: info
    ports:
      - "4533:4533"
    volumes:
      - "$DATA_ROOT/media/music:/music:ro"
      - "$DATA_ROOT/apps/navidrome/data:/data"
EOF
  docker compose -f "$STACKS_DIR/navidrome/docker-compose.yml" up -d
}

deploy_kiwix() {
  log "Preparing Kiwix Serve stack (.zim files in $DATA_ROOT/kiwix)..."
  mkdir -p "$STACKS_DIR/kiwix"
  cat > "$STACKS_DIR/kiwix/docker-compose.yml" <<EOF
services:
  kiwix:
    image: ghcr.io/kiwix/kiwix-serve:latest
    container_name: kiwix
    restart: unless-stopped
    command: ["*.zim"]
    ports:
      - "8082:8080"
    volumes:
      - "$DATA_ROOT/kiwix:/data:ro"
EOF
  if ls "$DATA_ROOT/kiwix"/*.zim >/dev/null 2>&1; then
    docker compose -f "$STACKS_DIR/kiwix/docker-compose.yml" up -d
  else
    warn "No .zim files found in $DATA_ROOT/kiwix. Kiwix was not started."
  fi
}

deploy_npm() {
  log "Preparing Nginx Proxy Manager stack..."
  mkdir -p "$STACKS_DIR/npm"
  cat > "$STACKS_DIR/npm/docker-compose.yml" <<EOF
services:
  app:
    image: 'jc21/nginx-proxy-manager:latest'
    container_name: nginx-proxy-manager
    restart: unless-stopped
    ports:
      - '80:80'
      - '81:81'
      - '443:443'
    volumes:
      - "$DATA_ROOT/apps/npm/data:/data"
      - "$DATA_ROOT/apps/npm/letsencrypt:/etc/letsencrypt"
EOF
  docker compose -f "$STACKS_DIR/npm/docker-compose.yml" up -d
}

# ==============================================================================
# Main execution
# ==============================================================================
main() {
  require_root
  check_prereqs

  if [[ "$SETUP_FOLDERS"    -eq 1 ]]; then setup_folders;    fi
  if [[ "$INSTALL_DOCKER"   -eq 1 ]]; then install_docker;   fi
  if [[ "$DEPLOY_ADGUARD"   -eq 1 ]]; then deploy_adguard;   fi
  if [[ "$DEPLOY_JELLYFIN"  -eq 1 ]]; then deploy_jellyfin;  fi
  if [[ "$DEPLOY_NAVIDROME" -eq 1 ]]; then deploy_navidrome; fi
  if [[ "$DEPLOY_KIWIX"     -eq 1 ]]; then deploy_kiwix;     fi
  if [[ "$DEPLOY_NPM"       -eq 1 ]]; then deploy_npm;       fi

  if [[ "$DEPLOY_PENTEST_LAB" -eq 1 ]]; then
    warn "Pentest lab is disabled until a proper setup exists."
  fi

  log "Done. Run 'docker ps' to verify the running containers."
}

main "$@"
