#!/usr/bin/env bash
# ==============================================================================
# m4c-ne vm-forge - creates Ubuntu 24.04 cloud-init VMs on a Proxmox VE host
# Presets: coolify | wazuh | greenbone | custom
# Run on the PROXMOX HOST (not inside a CT).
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


IMG_NAME="noble-server-cloudimg-amd64.img"
IMG_BASE="https://cloud-images.ubuntu.com/noble/current"
IMG_DIR="/var/lib/vz/template/iso"

PRESET=""; VMID=""; VM_NAME=""; CORES=""; RAM=""; DISK=""; STORAGE=""
BRIDGE="vmbr0"; LAB_BRIDGE=""; LAB_IP=""
IPCFG="dhcp"; GW=""; DNS="1.1.1.1"
CIUSER="m4c"; SSHKEY=""; PASSWORD=""

usage() {
  cat <<USAGE
Usage: $0 [--preset coolify|wazuh|greenbone|custom] [options]

Options:
  --vmid N            VM id (default: next free id)
  --name NAME         VM name (default: preset name)
  --cores N           vCPUs
  --ram MB            memory in MB
  --disk GB           disk size in GB
  --storage NAME      Proxmox storage for the disk (default: first active 'images' storage)
  --bridge NAME       main bridge (default: vmbr0)
  --ip CIDR           static IP for the main NIC, e.g. 192.168.100.50/24 (default: dhcp)
  --gw IP             gateway (required with a static --ip)
  --dns IP            DNS server for static setups (default: 1.1.1.1)
  --lab-bridge NAME   add a 2nd NIC on the isolated lab bridge (e.g. vmbr1)
  --lab-ip CIDR       static IP for the lab NIC, e.g. 10.66.0.10/24
  --user NAME         cloud-init user (default: m4c)
  --sshkey FILE       public key file (default: ~/.ssh/id_ed25519.pub or id_rsa.pub)
  --password PASS     cloud-init password (alternative to a key)
  --yes               do not ask for confirmation

Presets:  coolify  2 vCPU / 3 GB  / 40 GB
          wazuh    4 vCPU / 8 GB  / 60 GB   (official minimum for up to 25 agents)
          greenbone 2 vCPU / 4 GB / 40 GB
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --preset) PRESET="$2"; shift 2 ;;
    --vmid) VMID="$2"; shift 2 ;;
    --name) VM_NAME="$2"; shift 2 ;;
    --cores) CORES="$2"; shift 2 ;;
    --ram) RAM="$2"; shift 2 ;;
    --disk) DISK="$2"; shift 2 ;;
    --storage) STORAGE="$2"; shift 2 ;;
    --bridge) BRIDGE="$2"; shift 2 ;;
    --ip) IPCFG="$2"; shift 2 ;;
    --gw) GW="$2"; shift 2 ;;
    --dns) DNS="$2"; shift 2 ;;
    --lab-bridge) LAB_BRIDGE="$2"; shift 2 ;;
    --lab-ip) LAB_IP="$2"; shift 2 ;;
    --user) CIUSER="$2"; shift 2 ;;
    --sshkey) SSHKEY="$2"; shift 2 ;;
    --password) PASSWORD="$2"; shift 2 ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "Unknown option: $1" ;;
  esac
done

apply_preset() {
  case "$PRESET" in
    coolify)   : "${VM_NAME:=coolify}";   : "${CORES:=2}"; : "${RAM:=3072}"; : "${DISK:=40}" ;;
    wazuh)     : "${VM_NAME:=wazuh}";     : "${CORES:=4}"; : "${RAM:=8192}"; : "${DISK:=60}" ;;
    greenbone) : "${VM_NAME:=greenbone}"; : "${CORES:=2}"; : "${RAM:=4096}"; : "${DISK:=40}" ;;
    custom)    : "${VM_NAME:=custom-vm}"; : "${CORES:=2}"; : "${RAM:=2048}"; : "${DISK:=20}" ;;
    *) die "Unknown preset '$PRESET' (use coolify, wazuh, greenbone or custom)." ;;
  esac
}

pick_preset() {
  if [[ -n "$PRESET" ]]; then return 0; fi
  if [[ ! -t 0 ]]; then die "No --preset given and no interactive terminal."; fi
  echo "Choose a preset:"
  select PRESET in coolify wazuh greenbone custom; do
    if [[ -n "${PRESET:-}" ]]; then break; fi
  done
}

pick_sshkey() {
  if [[ -n "$PASSWORD" || -n "$SSHKEY" ]]; then return 0; fi
  local f
  for f in /root/.ssh/id_ed25519.pub /root/.ssh/id_rsa.pub; do
    if [[ -f "$f" ]]; then SSHKEY="$f"; return 0; fi
  done
  die "Give --sshkey FILE or --password (no public key found in /root/.ssh)."
}

ensure_image() {
  mkdir -p "$IMG_DIR"
  local path="$IMG_DIR/$IMG_NAME" want got
  want="$(curl -fsSL "$IMG_BASE/SHA256SUMS" | awk -v n="*$IMG_NAME" '$2==n || $2=="'"$IMG_NAME"'" {print $1; exit}')"
  [[ -n "$want" ]] || die "Could not read the checksum for $IMG_NAME."

  if [[ -f "$path" ]]; then
    got="$(sha256sum "$path" | awk '{print $1}')"
    if [[ "$got" == "$want" ]]; then
      log "Cloud image already downloaded and verified."
      IMG_PATH="$path"; return 0
    fi
    warn "Cached image is outdated or corrupt, downloading again."
  fi

  log "Downloading $IMG_NAME..."
  curl -fL --progress-bar "$IMG_BASE/$IMG_NAME" -o "$path"
  got="$(sha256sum "$path" | awk '{print $1}')"
  [[ "$got" == "$want" ]] || die "Checksum mismatch for the downloaded image."
  IMG_PATH="$path"
}

main() {
  banner "vm-forge · proxmox host" "cloud-init VM creator"
  require_root
  command -v qm >/dev/null 2>&1 || die "'qm' not found. Run this on the Proxmox host."

  pick_preset
  apply_preset
  pick_sshkey

  if [[ -z "$VMID" ]]; then VMID="$(pvesh get /cluster/nextid)"; fi
  if qm status "$VMID" >/dev/null 2>&1; then die "VM id $VMID already exists."; fi

  if [[ -z "$STORAGE" ]]; then
    STORAGE="$(pvesm status --content images 2>/dev/null | awk 'NR>1 && $3=="active" {print $1; exit}')"
  fi
  [[ -n "$STORAGE" ]] || die "No active storage with 'images' content. Use --storage."

  if [[ "$IPCFG" != "dhcp" && -z "$GW" ]]; then die "--gw is required with a static --ip."; fi
  if [[ -n "$LAB_BRIDGE" && ! -e "/sys/class/net/$LAB_BRIDGE" ]]; then
    die "Lab bridge $LAB_BRIDGE does not exist. Run proxmox-lab-network.sh first."
  fi

  local avail
  avail="$(ram_avail_mb)"
  if (( RAM + 1024 > avail )); then
    warn "Requested ${RAM} MB but the host only has ~${avail} MB available right now."
  fi

  echo "  VM id:     $VMID"
  echo "  Name:      $VM_NAME  (preset: $PRESET)"
  echo "  Resources: $CORES vCPU, ${RAM} MB RAM, ${DISK} GB disk on '$STORAGE'"
  echo "  Network:   $BRIDGE ($IPCFG)${LAB_BRIDGE:+ + lab NIC on $LAB_BRIDGE (${LAB_IP:-no IP})}"
  echo "  Login:     $CIUSER (${SSHKEY:+key $SSHKEY}${PASSWORD:+password})"
  echo
  confirm "Create this VM?" || die "Cancelled."

  ensure_image

  log "Creating VM $VMID..."
  qm create "$VMID" --name "$VM_NAME" --memory "$RAM" --cores "$CORES" --cpu host \
    --net0 "virtio,bridge=${BRIDGE}" --scsihw virtio-scsi-single --ostype l26 \
    --serial0 socket --vga serial0 --onboot 1

  if [[ -n "$LAB_BRIDGE" ]]; then
    qm set "$VMID" --net1 "virtio,bridge=${LAB_BRIDGE}"
  fi

  qm set "$VMID" --scsi0 "${STORAGE}:0,import-from=${IMG_PATH},discard=on" \
    || die "Disk import failed. This script needs Proxmox VE 8.1+ (import-from)."
  qm resize "$VMID" scsi0 "${DISK}G"
  qm set "$VMID" --ide2 "${STORAGE}:cloudinit" --boot order=scsi0

  qm set "$VMID" --ciuser "$CIUSER"
  if [[ -n "$SSHKEY" ]]; then qm set "$VMID" --sshkeys "$SSHKEY"; fi
  if [[ -n "$PASSWORD" ]]; then qm set "$VMID" --cipassword "$PASSWORD"; fi

  if [[ "$IPCFG" == "dhcp" ]]; then
    qm set "$VMID" --ipconfig0 "ip=dhcp"
  else
    qm set "$VMID" --ipconfig0 "ip=${IPCFG},gw=${GW}" --nameserver "$DNS"
  fi
  if [[ -n "$LAB_BRIDGE" && -n "$LAB_IP" ]]; then
    qm set "$VMID" --ipconfig1 "ip=${LAB_IP}"
  fi

  qm start "$VMID"

  log "VM $VMID ($VM_NAME) is booting."
  echo "  - First boot takes a minute (cloud-init). Find the IP in your router or use a static --ip."
  echo "  - Then copy the matching installer and run it inside the VM:"
  case "$PRESET" in
    coolify)   echo "      scp coolify-install.sh $CIUSER@<vm-ip>:~ && ssh $CIUSER@<vm-ip> 'sudo ./coolify-install.sh'" ;;
    wazuh)     echo "      scp wazuh-install.sh $CIUSER@<vm-ip>:~ && ssh $CIUSER@<vm-ip> 'sudo ./wazuh-install.sh'" ;;
    greenbone) echo "      scp greenbone-install.sh $CIUSER@<vm-ip>:~ && ssh $CIUSER@<vm-ip> 'sudo ./greenbone-install.sh'" ;;
  esac
}

main "$@"
