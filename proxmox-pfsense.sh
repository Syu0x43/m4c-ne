#!/usr/bin/env bash
# ==============================================================================
# m4c-ne pf-forge - pfSense in Proxmox as VPN & firewall for a pentesting lalb
# WAN=vmbr0 LAB=vmbr2
# Execute in Proxmox Host node.
# ==============================================================================
set -euo pipefail

VMID=""; ISO=""; LAB_NIC=""; STORAGE="local-lvm"
RAM=4096; CORES=2; DISK=32; CONNECT=0
WAN_BR="vmbr0"; LAB_BR="vmbr2"
ISO_DIR="/var/lib/vz/template/iso"

VERSION="2.0"
C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
C_GREEN=$'\033[1;32m'; C_RED=$'\033[1;31m'; C_CYAN=$'\033[1;36m'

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

log() { echo -e "\n${C_GREEN}[m4c-ne]${C_RESET} $1"; }
die() { echo -e "\n${C_RED}[m4c-ne/error]${C_RESET} $1" >&2; exit 1; }
confirm() { local a=""; read -rp "$1 [y/N] " a || true; [[ "$a" == [yY] ]]; }

usage() {
  cat <<USAGE
 1.- (Create):
  $0 --iso <<FilePath>>.iso[.gz] --lab-nic IFAZ [--vmid N] [--storage S]
Paso 2 (Connect the lab after pfsense configuration):
  $0 --connect-lab --vmid N
USAGE
}

list_nics() {
  echo "Interfaces (name, MAC, cable, bridge):"
  local d m
  for d in /sys/class/net/*; do
    [[ -e "$d/device" ]] || continue
    m="-"; [[ -e "$d/master" ]] && m="$(basename "$(readlink -f "$d/master")")"
    echo "  ${d##*/}  $(cat "$d/address")  cable=$(cat "$d/carrier" 2>/dev/null || echo '?')  $m"
  done
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --iso) ISO="$2"; shift 2 ;;
    --lab-nic) LAB_NIC="$2"; shift 2 ;;
    --vmid) VMID="$2"; shift 2 ;;
    --storage) STORAGE="$2"; shift 2 ;;
    --connect-lab) CONNECT=1; shift ;;
    -h|--help) usage; list_nics; exit 0 ;;
    *) usage; die "Unknown Option : $1" ;;
  esac
done

banner "pf-forge · proxmox host" "pfSense VM creator"
[[ "$EUID" -eq 0 ]] || die "Exec as root."
command -v qm >/dev/null || die "Not 'qm' known. Execute in proxmox/host."

connect_lab() {
  [[ -n "$VMID" ]] || die "Missing --vmid."
  local net1
  net1="$(qm config "$VMID" | sed -n 's/^net1: //p')"
  [[ "$net1" == *"link_down=1"* ]] || die "VM $VMID lab is already connected or does not exist"
  confirm "Have you already deleted the allow rules on the LAB interface and disabled anti-lockout?" || die "Canceled."
  qm set "$VMID" --net1 "${net1/,link_down=1/}"
  log "Lab connected"
}

check_nic() {  # $1 = nic, $2 = Destination bridge
  [[ -e "/sys/class/net/$1/device" ]] || { list_nics; die "'$1' is not a physical interface."; }
  if [[ -e "/sys/class/net/$1/master" ]]; then
    local m; m="$(basename "$(readlink -f "/sys/class/net/$1/master")")"
    [[ "$m" == "$2" ]] || die "$1 already belongs to $m."
  elif [[ -e "/sys/class/net/$2" ]]; then
    die "$2 already exists but does not use $1. Check it manually."
  fi
}


add_bridge() {  # $1 = bridge, $2 = nic
  [[ -e "/sys/class/net/$1" ]] && { log "$1 ya existe."; return 0; }
  # Not IPv4 nor IPv6:  Proxmox host shall not be reachable from LAB
  cat >> /etc/network/interfaces <<EOF

auto $1
iface $1 inet manual
    bridge-ports $2
    bridge-stp off
    bridge-fd 0
    post-up sysctl -w net.ipv6.conf.$1.disable_ipv6=1
EOF
}

create() {
  [[ -f "$ISO" ]] || { usage; die "Missing --iso (download the Netgate Installer AMD64 ISO)."; }
  [[ -n "$LAB_NIC" ]] || { list_nics; die "Missing --lab-nic."; }
  [[ ! -e /etc/network/interfaces.new ]] || die "There are pending network changes in the GUI. Apply or revert them."
  check_nic "$LAB_NIC" "$LAB_BR"
  [[ -n "$VMID" ]] || VMID="$(pvesh get /cluster/nextid)"
  qm status "$VMID" >/dev/null 2>&1 && die "VM $VMID already exists."

  echo "  VM $VMID: $CORES vCPU, $RAM MB, $DISK GB on $STORAGE"
  echo "  WAN=$WAN_BR  LAB=$LAB_BR($LAB_NIC, disconnected)"
  confirm "Continue?" || die "Canceled."

  local backup="/etc/network/interfaces.bak.$(date +%F-%H%M%S)"
  cp /etc/network/interfaces "$backup"
  add_bridge "$LAB_BR" "$LAB_NIC"
  if ! ifreload -a; then
    cp "$backup" /etc/network/interfaces; ifreload -a
    die "Network failed; restoring $backup."
  fi

  mkdir -p "$ISO_DIR"
  local name; name="$(basename "${ISO%.gz}")"
  if [[ "$ISO" == *.gz ]]; then
    gunzip -c "$ISO" > "$ISO_DIR/$name"
  elif [[ ! "$ISO" -ef "$ISO_DIR/$name" ]]; then
    cp "$ISO" "$ISO_DIR/$name"
  fi

  qm create "$VMID" --name pfsense --ostype other --cpu host --cores "$CORES" \
    --memory "$RAM" --balloon 0 --scsihw virtio-scsi-single --scsi0 "${STORAGE}:${DISK}" \
    --ide2 "local:iso/${name},media=cdrom" --boot "order=scsi0;ide2" --serial0 socket \
    --net0 "virtio,bridge=${WAN_BR}" \
    --net1 "virtio,bridge=${LAB_BR},link_down=1" \
    --onboot 1 --startup order=1
  qm start "$VMID"

  log "VM $VMID started. Open its console in the Proxmox GUI."
  cat <<NEXT
  1. Install pfSense CE: WAN=vtnet0 (DHCP), LAN=vtnet1 (will be the LAB).
  2. In the console: LAN = 10.0.66.1/24 with DHCP .100-.150
  3. In the GUI: allow management from WAN, delete the LAN allow rules.
  4. Run: $0 --connect-lab --vmid $VMID
NEXT
}


if (( CONNECT )); then connect_lab; else create; fi
