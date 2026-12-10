#!/usr/bin/env bash
# ==============================================================================
# m4c-ne nic-check - checks if a PCIe network card is detected and has link
# Run as root on the Proxmox HOST. Does not change network configuration.
# (only loads the driver, rescans PCI, and brings up interfaces without link)
# ==============================================================================
set -uo pipefail

VERSION="1.0"
PCI_ID="${1:-8086:10fb}"     # Intel 82599ES SFP+ (X520)
DRIVER="${2:-ixgbe}"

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
ok()   { echo "${C_GREEN}[ OK ]${C_RESET} $1"; }
warn() { echo "${C_YELLOW}[WARN]${C_RESET} $1"; }
fail() { echo "${C_RED}[FAIL]${C_RESET} $1"; }

banner "nic-check · proxmox host" "PCI $PCI_ID / $DRIVER"
[[ "$EUID" -eq 0 ]] || { fail "Run as root."; exit 1; }

# 1. Driver
if modprobe "$DRIVER" 2>/dev/null; then ok "Driver $DRIVER loaded."
else fail "Could not load $DRIVER."; fi

# 2. PCI Bus
echo 1 > /sys/bus/pci/rescan; sleep 3
devs="$(lspci -D -d "$PCI_ID" | awk '{print $1}')"
if [[ -z "$devs" ]]; then
  fail "The card does NOT appear on the PCI bus: this is not a driver issue."
  echo "  Detected network controllers:"
  lspci -nn | grep -iE "ethernet|network" | sed 's/^/    /'
  echo "  Check: reseating it in the x16 slot, BIOS settings, and testing it on another PC."
  exit 1
fi
ok "Card detected at: $(echo $devs)"

# 3. Ports
good=0
for dev in $devs; do
  echo; echo "${C_BOLD}PCI Port $dev${C_RESET}"
  lspci -s "$dev" -vv | grep -E "LnkSta:|Kernel driver" | sed 's/^[[:space:]]*/    /'
  ifaces="$(ls "/sys/bus/pci/devices/$dev/net" 2>/dev/null)"
  if [[ -z "$ifaces" ]]; then
    fail "No network interface (check driver errors below)."; continue
  fi
  for i in $ifaces; do
    ip link set "$i" up 2>/dev/null; sleep 5
    if [[ "$(cat "/sys/class/net/$i/carrier" 2>/dev/null)" == "1" ]]; then
      ok "$i linked at $(cat "/sys/class/net/$i/speed") Mb/s"; good=$((good+1))
    else
      warn "$i no link (cable, transceiver, or remote device powered off)."
    fi
    echo "    MAC: $(cat "/sys/class/net/$i/address")"
  done
done

# 4. Kernel messages
echo; echo "${C_BOLD}Latest $DRIVER messages${C_RESET}"
dmesg | grep -iE "$DRIVER|sfp" | tail -15
if dmesg | grep -qi "unsupported SFP"; then
  warn "Transceiver rejected: use the allow_unsupported_sfp=1 option for $DRIVER."
fi

echo; echo "Ports with link: $good"
(( good > 0 ))
