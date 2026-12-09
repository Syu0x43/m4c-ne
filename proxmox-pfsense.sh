#!/usr/bin/env bash
# ==============================================================================
# m4c-ne pf-forge - pfSense en Proxmox solo como VPN y firewall de laboratorio
# WAN=vmbr0 (tu red actual, no se modifica)  LAB=vmbr2
# Ejecutar en el HOST Proxmox.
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
Paso 1 (crear):
  $0 --iso ARCHIVO.iso[.gz] --lab-nic IFAZ [--vmid N] [--storage S]
Paso 2 (conectar el laboratorio, ya sin reglas allow):
  $0 --connect-lab --vmid N
USAGE
}

list_nics() {
  echo "Interfaces físicas (nombre, MAC, cable, puente):"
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
    *) usage; die "Opción desconocida: $1" ;;
  esac
done

banner "pf-forge · proxmox host" "pfSense VM creator"
[[ "$EUID" -eq 0 ]] || die "Ejecuta como root."
command -v qm >/dev/null || die "No existe 'qm'. Ejecuta en el host Proxmox."

connect_lab() {
  [[ -n "$VMID" ]] || die "Falta --vmid."
  local net1
  net1="$(qm config "$VMID" | sed -n 's/^net1: //p')"
  [[ "$net1" == *"link_down=1"* ]] || die "El lab de la VM $VMID ya está conectado o no existe."
  confirm "¿Ya borraste las reglas allow de la interfaz LAB y desactivaste anti-lockout?" || die "Cancelado."
  qm set "$VMID" --net1 "${net1/,link_down=1/}"
  log "Laboratorio conectado."
}

check_nic() {  # $1 = nic, $2 = puente destino
  [[ -e "/sys/class/net/$1/device" ]] || { list_nics; die "'$1' no es una interfaz física."; }
  if [[ -e "/sys/class/net/$1/master" ]]; then
    local m; m="$(basename "$(readlink -f "/sys/class/net/$1/master")")"
    [[ "$m" == "$2" ]] || die "$1 ya pertenece a $m."
  elif [[ -e "/sys/class/net/$2" ]]; then
    die "$2 ya existe pero no usa $1. Revísalo a mano."
  fi
}

add_bridge() {  # $1 = puente, $2 = nic
  [[ -e "/sys/class/net/$1" ]] && { log "$1 ya existe."; return 0; }
  # Sin IPv4 ni IPv6: el host Proxmox no debe ser alcanzable desde el LAB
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
  [[ -f "$ISO" ]] || { usage; die "Falta --iso (descarga el Netgate Installer AMD64 ISO)."; }
  [[ -n "$LAB_NIC" ]] || { list_nics; die "Falta --lab-nic."; }
  [[ ! -e /etc/network/interfaces.new ]] || die "Hay cambios de red pendientes en la GUI. Aplícalos o reviértelos."
  check_nic "$LAB_NIC" "$LAB_BR"
  [[ -n "$VMID" ]] || VMID="$(pvesh get /cluster/nextid)"
  qm status "$VMID" >/dev/null 2>&1 && die "La VM $VMID ya existe."

  echo "  VM $VMID: $CORES vCPU, $RAM MB, $DISK GB en $STORAGE"
  echo "  WAN=$WAN_BR  LAB=$LAB_BR($LAB_NIC, desconectado)"
  confirm "¿Continuar?" || die "Cancelado."

  local backup="/etc/network/interfaces.bak.$(date +%F-%H%M%S)"
  cp /etc/network/interfaces "$backup"
  add_bridge "$LAB_BR" "$LAB_NIC"
  if ! ifreload -a; then
    cp "$backup" /etc/network/interfaces; ifreload -a
    die "Falló la red; restauré $backup."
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

  log "VM $VMID iniciada. Abre su consola en la GUI de Proxmox."
  cat <<NEXT
  1. Instala pfSense CE: WAN=vtnet0 (DHCP), LAN=vtnet1 (será el LAB).
  2. En la consola: LAN = 10.0.66.1/24 con DHCP .100-.150
  3. En la GUI: permite administrar desde WAN, borra las reglas allow de LAN.
  4. Ejecuta: $0 --connect-lab --vmid $VMID
NEXT
}

if (( CONNECT )); then connect_lab; else create; fi
