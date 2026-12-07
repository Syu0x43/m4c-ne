#!/usr/bin/env bash
# ==============================================================================
# m4c-ne wazuh - all-in-one Wazuh SIEM (manager + indexer + dashboard)
# Run inside a dedicated VM, Ubuntu 22.04/24.04 LTS recommended.
# Official minimum for up to 25 agents: 4 vCPU, 8 GB RAM, 50 GB disk.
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


WAZUH_VERSION="${WAZUH_VERSION:-4.14}"   # verify the current stable at documentation.wazuh.com
LAN_CIDR=""; LAB_CIDR=""
FORCE=0

usage() {
  cat <<USAGE
Usage: sudo $0 [options]

Options:
  --version X.Y     Wazuh branch to install (default: $WAZUH_VERSION)
  --lan-cidr CIDR   your LAN, e.g. 192.168.100.0/24  -> enables a UFW firewall
  --lab-cidr CIDR   the isolated lab, e.g. 10.66.0.0/24 (agents: tcp 1514/1515 only)
  --force           ignore hardware/OS checks
  --yes             do not ask for confirmation

With --lan-cidr, UFW is configured so that:
  - SSH, dashboard (443) and API (55000) are reachable from the LAN only
  - the lab can reach ONLY tcp 1514 (agent events) and 1515 (enrollment)
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) WAZUH_VERSION="$2"; shift 2 ;;
    --lan-cidr) LAN_CIDR="$2"; shift 2 ;;
    --lab-cidr) LAB_CIDR="$2"; shift 2 ;;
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
    ubuntu) ;;
    *) check_fail "Official Wazuh quickstart targets Ubuntu / RHEL-family. Found '$(os_id)'." ;;
  esac

  local cores ram disk
  cores="$(nproc)"; ram="$(ram_mb)"; disk="$(disk_free_gb /)"
  if (( cores < 4 )); then check_fail "Wazuh recommends 4 vCPU (found $cores)."; fi
  if (( ram < 7500 )); then check_fail "Wazuh recommends 8 GB RAM (found ${ram} MB)."; fi
  if (( disk < 50 )); then check_fail "Wazuh recommends 50 GB free disk (found ${disk} GB)."; fi

  local p busy=""
  for p in 443 1514 1515 55000 9200; do
    if port_in_use "$p"; then busy+=" $p"; fi
  done
  if [[ -n "$busy" ]]; then check_fail "These ports are already in use:$busy"; fi

  if (( PROBLEMS > 0 && FORCE == 0 )); then
    die "$PROBLEMS preflight problem(s). Fix them or re-run with --force."
  fi
  if (( PROBLEMS == 0 )); then log "Preflight OK."; fi
}

configure_ufw() {
  log "Configuring UFW (LAN: $LAN_CIDR${LAB_CIDR:+, lab: $LAB_CIDR})..."
  apt-get install -y ufw
  ufw --force reset >/dev/null
  ufw default deny incoming
  ufw default allow outgoing
  ufw allow from "$LAN_CIDR" to any port 22 proto tcp
  ufw allow from "$LAN_CIDR" to any port 443 proto tcp
  ufw allow from "$LAN_CIDR" to any port 55000 proto tcp
  ufw allow from "$LAN_CIDR" to any port 1514 proto tcp
  ufw allow from "$LAN_CIDR" to any port 1515 proto tcp
  if [[ -n "$LAB_CIDR" ]]; then
    ufw allow from "$LAB_CIDR" to any port 1514 proto tcp
    ufw allow from "$LAB_CIDR" to any port 1515 proto tcp
  fi
  ufw --force enable
}

main() {
  banner "wazuh · siem installer" "all-in-one, version ${WAZUH_VERSION}"
  require_root
  command -v curl >/dev/null 2>&1 || { apt-get update && apt-get install -y curl; }
  preflight

  local url="https://packages.wazuh.com/${WAZUH_VERSION}/wazuh-install.sh"
  echo "  Installer: $url"
  echo "  Takes about 10-20 minutes and needs internet access."
  echo
  confirm "Install Wazuh ${WAZUH_VERSION} (all-in-one) now?" || die "Cancelled."

  local workdir="/root/wazuh-install"
  mkdir -p "$workdir"
  cd "$workdir"
  curl -fsSL "$url" -o wazuh-install.sh
  bash ./wazuh-install.sh -a 2>&1 | tee wazuh-install.log

  if [[ -f /etc/apt/sources.list.d/wazuh.list ]]; then
    log "Disabling the Wazuh apt repository (recommended to avoid accidental upgrades)..."
    sed -i 's/^deb/#deb/' /etc/apt/sources.list.d/wazuh.list
  fi

  if [[ -n "$LAN_CIDR" ]]; then
    configure_ufw
  else
    warn "No --lan-cidr: no host firewall was configured. The API (55000) listens on all addresses."
  fi

  local ip
  ip="$(primary_ip)"
  log "Wazuh is installed."
  cat <<NEXT
  Dashboard:  https://${ip}   (user: admin)
  Passwords:  sudo tar -O -xvf ${workdir}/wazuh-install-files.tar wazuh-install-files/wazuh-passwords.txt
  Full log:   ${workdir}/wazuh-install.log

Enroll the pentest PC (run on THAT machine, version must not be newer than the manager):
  ./pentest-lab-setup.sh setup --wazuh-ip <this VM's lab IP> --wazuh-version ${WAZUH_VERSION}

Ports: 443 dashboard | 1514 agent events | 1515 enrollment | 55000 API
Tip: after all agents are enrolled you can close 1515 until you add new agents.
NEXT
}

main "$@"
