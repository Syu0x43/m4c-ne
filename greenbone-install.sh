#!/usr/bin/env bash
# ==============================================================================
# m4c-ne greenbone - Greenbone Community Edition (OpenVAS) via official containers
# Run inside a dedicated VM (Ubuntu/Debian). Scan ONLY networks you own.
# ==============================================================================
set -euo pipefail

VERSION="1.0"
ASSUME_YES=0

C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
C_GREEN=$'\033[1;32m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[1;31m'; C_CYAN=$'\033[1;36m'

banner() {  # $1 = subtitle, $2 = extra info line
  echo
  echo "${C_CYAN} ██    ██    ██${C_RESET}"
  echo "${C_CYAN}  ██   ██   ██ ${C_RESET}   ${C_BOLD}m4c-ne${C_RESET}"
  echo "${C_CYAN}   ██  ██  ██  ${C_RESET}   ${C_DIM}──────────────────────────────${C_RESET}"
  echo "${C_CYAN}    ████████   ${C_RESET}   ${C_BOLD}${1}${C_RESET} ${C_DIM}v${VERSION}${C_RESET}"
  echo "${C_CYAN}   ██  ██  ██  ${C_RESET}   ${C_DIM}host: $(hostname)${C_RESET}"
  echo "${C_CYAN}  ██   ██   ██ ${C_RESET}   ${C_DIM}${2:-}${C_RESET}"
  echo "${C_CYAN} ██    ██    ██${C_RESET}"
  echo
}

log()  { echo -e "\n${C_GREEN}[m4c-ne]${C_RESET} $1"; }
warn() { echo -e "\n${C_YELLOW}[m4c-ne/warn]${C_RESET} $1"; }
die()  { echo -e "\n${C_RED}[m4c-ne/error]${C_RESET} $1" >&2; exit 1; }

require_root() {
  if [[ "$EUID" -ne 0 ]]; then die "Run as root or with sudo."; fi
}

confirm() {  # $1 = question
  if (( ASSUME_YES == 1 )); then return 0; fi
  local ans=""
  read -rp "$1 [y/N] " ans || true
  [[ "$ans" == "y" || "$ans" == "Y" ]]
}

os_id() { ( . /etc/os-release && echo "$ID" ); }

ram_mb()  { awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo; }
ram_avail_mb() { awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo; }
disk_free_gb() { df -BG --output=avail "${1:-/}" | tail -1 | tr -dc '0-9'; }
primary_ip() { hostname -I 2>/dev/null | awk '{print $1}'; }

port_in_use() {  # $1 = tcp port
  ss -H -lnt 2>/dev/null | awk '{print $4}' | grep -qE ":$1$"
}

install_docker_engine() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    log "Docker and Compose are already installed, skipping."
    return 0
  fi

  local distro
  distro="$(os_id)"
  case "$distro" in
    debian|ubuntu) ;;
    *) die "Unsupported distro '$distro' for automatic Docker install." ;;
  esac

  log "Installing dependencies..."
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl gnupg lsb-release

  log "Installing Docker Engine..."
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://download.docker.com/linux/${distro}/gpg" | gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg
  chmod a+r /etc/apt/keyrings/docker.gpg

  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${distro} $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
    > /etc/apt/sources.list.d/docker.list

  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
}


GB_DIR="/opt/greenbone-community-container"
COMPOSE_URL="https://greenbone.github.io/docs/latest/_static/docker-compose-22.4.yml"
PROJECT="greenbone-community-edition"
BIND="0.0.0.0"
ADMIN_PASSWORD=""
CMD=""

usage() {
  cat <<USAGE
Usage: sudo $0 [command] [options]

Commands:
  install    (default) install and start Greenbone
  update     pull newer images and restart
  status     show containers
  password   set a new admin password
  stop       stop the stack

Options:
  --bind IP          address for the web UI (default: 0.0.0.0, use 127.0.0.1 for local only)
  --password PASS    admin password (default: random, saved to /root/greenbone-admin-password.txt)
  --yes              do not ask for confirmation
USAGE
}

if [[ $# -gt 0 && "$1" != --* ]]; then CMD="$1"; shift; fi
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bind) BIND="$2"; shift 2 ;;
    --password) ADMIN_PASSWORD="$2"; shift 2 ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "Unknown option: $1" ;;
  esac
done

dc() { docker compose -f "$GB_DIR/docker-compose.yml" -p "$PROJECT" "$@"; }

gen_password() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c 20; echo; }

set_admin_password() {
  local pass="$1" tries=0
  log "Setting the admin password (waiting for gvmd to be ready)..."
  until dc exec -T -u gvmd gvmd gvmd --user=admin --new-password="$pass" >/dev/null 2>&1; do
    tries=$((tries + 1))
    if (( tries > 40 )); then die "gvmd is not ready after ~7 minutes. Check: docker compose logs gvmd"; fi
    sleep 10
  done
  umask 077
  printf 'user: admin\npassword: %s\n' "$pass" > /root/greenbone-admin-password.txt
}

cmd_install() {
  case "$(os_id)" in debian|ubuntu) ;; *) die "Debian or Ubuntu is required." ;; esac

  local ram; ram="$(ram_mb)"
  if (( ram < 3500 )); then warn "Greenbone is comfortable with 4 GB RAM (found ${ram} MB)."; fi
  echo "  Install dir: $GB_DIR"
  echo "  Web UI bind: $BIND:9392"
  echo "  The first feed sync downloads a lot of data and can take from 20 minutes to"
  echo "  several hours. Scans are only reliable once it finishes."
  echo
  confirm "Install Greenbone Community Edition?" || die "Cancelled."

  install_docker_engine
  mkdir -p "$GB_DIR"
  log "Downloading the official compose file..."
  curl -fsSL "$COMPOSE_URL" -o "$GB_DIR/docker-compose.yml"

  # The official file publishes the UI on 127.0.0.1 only; adjust if requested.
  if [[ "$BIND" != "127.0.0.1" ]]; then
    sed -i "s/127\.0\.0\.1:9392:80/${BIND}:9392:80/" "$GB_DIR/docker-compose.yml"
  fi
  if ! grep -q "${BIND}:9392:80" "$GB_DIR/docker-compose.yml"; then
    warn "Could not find the 9392 port mapping in the compose file; the UI may stay on localhost."
  fi

  log "Pulling images (this is large)..."
  dc pull
  log "Starting the stack..."
  dc up -d

  [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD="$(gen_password)"
  set_admin_password "$ADMIN_PASSWORD"

  log "Greenbone is starting."
  cat <<NEXT
  Web UI:    http://$(primary_ip):9392   (user: admin)
  Password:  saved in /root/greenbone-admin-password.txt
  The feeds are still syncing; the UI shows the status under Administration > Feed Status.

  Tips:
    - Scan your own pentest PC and the Metasploitable VM from here (this VM must be able to reach the lab).
    - Update later with:  $0 update
NEXT
}

main() {
  banner "greenbone · scanner installer" "OpenVAS community containers"
  require_root
  case "${CMD:-install}" in
    install)  cmd_install ;;
    update)   dc pull && dc up -d && log "Updated." ;;
    status)   dc ps ;;
    password)
      [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD="$(gen_password)"
      set_admin_password "$ADMIN_PASSWORD"
      log "New password saved in /root/greenbone-admin-password.txt"
      ;;
    stop)     dc down ;;
    -h|--help) usage ;;
    *) usage; die "Unknown command: $CMD" ;;
  esac
}

main "$@"
