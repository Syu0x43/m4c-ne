#!/usr/bin/env bash
# ==============================================================================
# m4c-ne lab-net - isolated pentest network on the Proxmox host
#
#   Internet ── router ── Proxmox ── NIC 1 (vmbr0, normal LAN)
#                            └────── NIC 2 (vmbr1, isolated lab) ── pentest PC
#
# What it enforces for traffic coming IN from the pentest PC's NIC:
#   - only established replies and ARP
#   - new connections ONLY to the Wazuh VM on tcp 1514/1515
#   - everything else is dropped (internet, LAN, Proxmox host, other VMs)
# The host gets NO IP on the lab bridge.
#
# Run on the PROXMOX HOST.   Commands: apply | status | remove | nics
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


CONF_DIR="/etc/m4c-ne"
NFT_FILE="$CONF_DIR/lab-firewall.nft"
IFACE_FILE="/etc/network/interfaces.d/m4c-lab"
UNIT_FILE="/etc/systemd/system/m4c-lab-firewall.service"

CMD=""; NIC=""; BRIDGE="vmbr1"; WAZUH_IP=""

usage() {
  cat <<USAGE
Usage: $0 <command> [options]

Commands:
  nics      list network interfaces and what they are used for
  apply     create the lab bridge and load the firewall
  status    show bridge, firewall and counters
  remove    remove the firewall and the lab bridge

Options for apply:
  --nic NAME        physical NIC connected to the pentest PC (required)
  --wazuh-ip IP     IP of the Wazuh VM on the lab bridge, e.g. 10.66.0.10 (required)
  --bridge NAME     lab bridge name (default: vmbr1)
  --yes             do not ask for confirmation
USAGE
}

if [[ $# -gt 0 ]]; then CMD="$1"; shift; fi
while [[ $# -gt 0 ]]; do
  case "$1" in
    --nic) NIC="$2"; shift 2 ;;
    --wazuh-ip) WAZUH_IP="$2"; shift 2 ;;
    --bridge) BRIDGE="$2"; shift 2 ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "Unknown option: $1" ;;
  esac
done

cmd_nics() {
  local path dev master addr state
  printf '%-14s %-8s %-12s %s\n' "INTERFACE" "STATE" "BRIDGE" "IPv4"
  for path in /sys/class/net/*; do
    dev="$(basename "$path")"
    if [[ "$dev" == "lo" || ! -e "/sys/class/net/$dev/device" ]]; then continue; fi
    state="$(cat "/sys/class/net/$dev/operstate" 2>/dev/null || echo ?)"
    master="-"
    if [[ -e "/sys/class/net/$dev/master" ]]; then master="$(basename "$(readlink "/sys/class/net/$dev/master")")"; fi
    addr="$(ip -4 -o addr show dev "$dev" | awk '{print $4}' | paste -sd, -)"
    printf '%-14s %-8s %-12s %s\n' "$dev" "$state" "$master" "${addr:--}"
  done
  echo
  echo "The lab NIC must be UNUSED: no bridge, no IP, not the default route."
}

validate_apply() {
  [[ -n "$NIC" ]] || die "--nic is required (see: $0 nics)."
  [[ -n "$WAZUH_IP" ]] || die "--wazuh-ip is required."
  [[ "$WAZUH_IP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid --wazuh-ip."
  [[ -e "/sys/class/net/$NIC" ]] || die "Interface $NIC does not exist."
  if ip route show default | grep -qw "$NIC"; then die "$NIC carries the default route. Refusing to use it."; fi
  if [[ -e "/sys/class/net/$NIC/master" ]]; then die "$NIC already belongs to a bridge."; fi
  if ip -4 -o addr show dev "$NIC" | grep -q inet; then die "$NIC has an IP address. Use an unused NIC."; fi
  if [[ -e "/sys/class/net/$BRIDGE" && ! -f "$IFACE_FILE" ]]; then die "Bridge $BRIDGE already exists and was not created by this script."; fi
  command -v ifreload >/dev/null 2>&1 || die "ifreload (ifupdown2) not found. This script expects Proxmox VE."
}

write_firewall() {
  mkdir -p "$CONF_DIR"
  cat > "$NFT_FILE" <<EOF
# Generated by m4c-ne lab-net - do not edit by hand
table bridge m4c_lab
delete table bridge m4c_lab
table inet m4c_lab_host
delete table inet m4c_lab_host

table bridge m4c_lab {
  chain forward {
    type filter hook forward priority filter; policy accept;

    # Frames entering the bridge from the pentest PC's NIC
    iifname "$NIC" ct state established,related accept
    iifname "$NIC" ether type arp accept
    iifname "$NIC" ip daddr $WAZUH_IP tcp dport { 1514, 1515 } ct state new accept
    iifname "$NIC" limit rate 5/second log prefix "m4c-lab-drop: "
    iifname "$NIC" counter drop
  }

  chain input {
    type filter hook input priority filter; policy accept;
    # Anything from the lab addressed to the host itself
    iifname "$NIC" counter drop
  }
}

table inet m4c_lab_host {
  chain input {
    type filter hook input priority -10; policy accept;
    iifname "$BRIDGE" counter drop
  }
  chain forward {
    type filter hook forward priority -10; policy accept;
    iifname "$BRIDGE" counter drop
    oifname "$BRIDGE" counter drop
  }
}
EOF

  cat > "$UNIT_FILE" <<EOF
[Unit]
Description=m4c-ne isolated lab firewall
Wants=network-pre.target
Before=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f $NFT_FILE
ExecStop=-/usr/sbin/nft delete table bridge m4c_lab
ExecStop=-/usr/sbin/nft delete table inet m4c_lab_host

[Install]
WantedBy=multi-user.target
EOF
}

cmd_apply() {
  require_root
  validate_apply

  echo "  Lab NIC:    $NIC  ->  bridge $BRIDGE (no IP on the host)"
  echo "  Wazuh VM:   $WAZUH_IP (tcp 1514/1515 allowed from the lab)"
  echo "  Everything else from the lab is dropped."
  echo
  confirm "Apply this configuration?" || die "Cancelled."

  command -v nft >/dev/null 2>&1 || apt-get install -y nftables
  modprobe nf_conntrack >/dev/null 2>&1 || true
  modprobe nf_conntrack_bridge >/dev/null 2>&1 || true

  if ! grep -qE '^source /etc/network/interfaces.d/\*' /etc/network/interfaces; then
    echo 'source /etc/network/interfaces.d/*' >> /etc/network/interfaces
  fi

  cat > "$IFACE_FILE" <<EOF
# Generated by m4c-ne lab-net
auto $NIC
iface $NIC inet manual

auto $BRIDGE
iface $BRIDGE inet manual
    bridge-ports $NIC
    bridge-stp off
    bridge-fd 0
#m4c-ne isolated lab bridge
EOF

  write_firewall

  log "Loading firewall first (fail closed), then the bridge..."
  nft -f "$NFT_FILE"
  systemctl daemon-reload
  systemctl enable m4c-lab-firewall.service >/dev/null 2>&1
  ifreload -a

  log "Done."
  cat <<NEXT
Next steps:
  1. Create the Wazuh VM on the lab bridge:
       ./proxmox-create-vm.sh --preset wazuh --lab-bridge $BRIDGE --lab-ip ${WAZUH_IP}/24
  2. On the pentest PC set a STATIC IP in the same subnet, with NO gateway and no DNS.
  3. Verify from the pentest PC:
       ping 1.1.1.1            -> must FAIL
       ping <your LAN gateway> -> must FAIL
       nc -zv $WAZUH_IP 1514   -> must SUCCEED (once Wazuh is installed)
  4. Watch drops with:  $0 status
NEXT
}

cmd_status() {
  echo "${C_BOLD}Bridge${C_RESET}"
  ip -br link show "$BRIDGE" 2>/dev/null || echo "  $BRIDGE not present"
  echo
  echo "${C_BOLD}Firewall tables${C_RESET}"
  nft list table bridge m4c_lab 2>/dev/null || echo "  bridge m4c_lab: not loaded"
  nft list table inet m4c_lab_host 2>/dev/null || echo "  inet m4c_lab_host: not loaded"
}

cmd_remove() {
  require_root
  confirm "Remove the lab firewall and the $BRIDGE bridge config?" || die "Cancelled."
  systemctl disable --now m4c-lab-firewall.service >/dev/null 2>&1 || true
  nft delete table bridge m4c_lab 2>/dev/null || true
  nft delete table inet m4c_lab_host 2>/dev/null || true
  rm -f "$UNIT_FILE" "$NFT_FILE" "$IFACE_FILE"
  systemctl daemon-reload
  ifreload -a || true
  log "Removed. (Stop VMs using $BRIDGE before the bridge disappears.)"
}

main() {
  banner "lab-net · proxmox host" "isolated pentest network"
  case "$CMD" in
    nics)   cmd_nics ;;
    apply)  cmd_apply ;;
    status) cmd_status ;;
    remove) cmd_remove ;;
    ""|-h|--help) usage ;;
    *) usage; die "Unknown command: $CMD" ;;
  esac
}

main "$@"
