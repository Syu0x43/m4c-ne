#!/usr/bin/env bash
# ==============================================================================
# m4c-ne coolify - preflight checks + official Coolify installer
# Run inside a dedicated VM (Ubuntu LTS / Debian). Coolify takes over Docker and
# ports 80/443, so do NOT run it on your general-purpose docker-host.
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


INSTALLER_URL="https://cdn.coollabs.io/coolify/install.sh"
ADMIN_USER=""; ADMIN_EMAIL=""; ADMIN_PASSWORD=""
FORCE=0

usage() {
  cat <<USAGE
Usage: sudo $0 [options]

Options:
  --admin-email EMAIL      create the first admin automatically (needs --admin-password)
  --admin-password PASS    password for that admin (min 8 chars)
  --admin-user NAME        username for that admin (optional)
  --force                  continue even if preflight checks fail
  --yes                    do not ask for confirmation

Without --admin-*, open http://<ip>:8000 right after the install and create the
admin account yourself AS SOON AS POSSIBLE (the first visitor becomes admin).
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --admin-email) ADMIN_EMAIL="$2"; shift 2 ;;
    --admin-password) ADMIN_PASSWORD="$2"; shift 2 ;;
    --admin-user) ADMIN_USER="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "Unknown option: $1" ;;
  esac
done

PROBLEMS=0
check_fail() { warn "$1"; PROBLEMS=$((PROBLEMS + 1)); }

preflight() {
  log "Running preflight checks..."

  case "$(os_id)" in
    debian|ubuntu) ;;
    *) check_fail "Unsupported base OS '$(os_id)'. Use Debian or Ubuntu LTS." ;;
  esac

  local cores ram disk
  cores="$(nproc)"; ram="$(ram_mb)"; disk="$(disk_free_gb /)"
  if (( cores < 2 )); then check_fail "Coolify needs at least 2 CPU cores (found $cores)."; fi
  if (( ram < 1900 )); then check_fail "Coolify needs at least 2 GB RAM (found ${ram} MB)."; fi
  if (( disk < 10 )); then check_fail "Coolify needs at least 10 GB free disk (found ${disk} GB)."; fi

  local p busy=""
  for p in 80 443 8000 6001 6002; do
    if port_in_use "$p"; then busy+=" $p"; fi
  done
  if [[ -n "$busy" ]]; then check_fail "These ports are already in use:$busy"; fi

  if command -v docker >/dev/null 2>&1 && [[ -n "$(docker ps -q 2>/dev/null || true)" ]]; then
    check_fail "Docker already has running containers. A fresh VM is strongly recommended."
  fi
  if command -v snap >/dev/null 2>&1 && snap list docker >/dev/null 2>&1; then
    check_fail "Docker is installed via snap. Remove it first (snap remove docker)."
  fi

  if (( PROBLEMS > 0 && FORCE == 0 )); then
    die "$PROBLEMS preflight problem(s). Fix them or re-run with --force."
  fi
  if (( PROBLEMS == 0 )); then log "Preflight OK."; fi
}

main() {
  banner "coolify · installer" "self-hosted PaaS (Render alternative)"
  require_root
  command -v curl >/dev/null 2>&1 || { apt-get update && apt-get install -y curl; }
  preflight

  local tmp
  tmp="$(mktemp)"
  log "Downloading the official installer..."
  curl -fsSL "$INSTALLER_URL" -o "$tmp"
  echo "  Source:  $INSTALLER_URL"
  echo "  SHA-256: $(sha256sum "$tmp" | awk '{print $1}')"
  echo "  Review it first if you want:  less $tmp"
  echo
  confirm "Run the Coolify installer now?" || die "Cancelled."

  if [[ -n "$ADMIN_EMAIL" ]]; then export ROOT_USER_EMAIL="$ADMIN_EMAIL"; fi
  if [[ -n "$ADMIN_PASSWORD" ]]; then export ROOT_USER_PASSWORD="$ADMIN_PASSWORD"; fi
  if [[ -n "$ADMIN_USER" ]]; then export ROOT_USERNAME="$ADMIN_USER"; fi

  bash "$tmp"
  rm -f "$tmp"

  local env_file="/data/coolify/source/.env" backup
  if [[ -f "$env_file" ]]; then
    backup="/root/coolify-env-backup-$(date +%Y%m%d-%H%M%S)"
    cp "$env_file" "$backup"
    chmod 600 "$backup"
    log "Installation secrets backed up to $backup"
    warn "Copy that file OFF this VM. Without it you cannot restore Coolify."
  fi

  log "Done. Open http://$(primary_ip):8000"
  cat <<NEXT
  - Create the admin account right away (unless you passed --admin-*).
  - Ports used: 8000 (UI), 6001/6002 (realtime/terminal), 80/443 (proxy for your apps).
  - Point a domain or wildcard DNS at this VM to publish your front/back demos.
NEXT
}

main "$@"
