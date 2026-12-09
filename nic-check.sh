#!/usr/bin/env bash
# ==============================================================================
# m4c-ne nic-check - revisa si una tarjeta de red PCIe se detecta y tiene enlace
# Ejecutar como root en el HOST Proxmox. No cambia la configuración de red.
# (solo carga el driver, reescanea PCI y levanta interfaces sin enlace)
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
[[ "$EUID" -eq 0 ]] || { fail "Ejecuta como root."; exit 1; }

# 1. Driver
if modprobe "$DRIVER" 2>/dev/null; then ok "Driver $DRIVER cargado."
else fail "No se pudo cargar $DRIVER."; fi

# 2. Bus PCI
echo 1 > /sys/bus/pci/rescan; sleep 3
devs="$(lspci -D -d "$PCI_ID" | awk '{print $1}')"
if [[ -z "$devs" ]]; then
  fail "La tarjeta NO aparece en el bus PCI: no es un problema de driver."
  echo "  Controladores de red detectados:"
  lspci -nn | grep -iE "ethernet|network" | sed 's/^/    /'
  echo "  Revisa: reasentarla en la ranura x16, BIOS, y probarla en otra PC."
  exit 1
fi
ok "Tarjeta detectada en: $(echo $devs)"

# 3. Puertos
good=0
for dev in $devs; do
  echo; echo "${C_BOLD}Puerto PCI $dev${C_RESET}"
  lspci -s "$dev" -vv | grep -E "LnkSta:|Kernel driver" | sed 's/^[[:space:]]*/    /'
  ifaces="$(ls "/sys/bus/pci/devices/$dev/net" 2>/dev/null)"
  if [[ -z "$ifaces" ]]; then
    fail "Sin interfaz de red (mira los errores del driver abajo)."; continue
  fi
  for i in $ifaces; do
    ip link set "$i" up 2>/dev/null; sleep 5
    if [[ "$(cat "/sys/class/net/$i/carrier" 2>/dev/null)" == "1" ]]; then
      ok "$i con enlace a $(cat "/sys/class/net/$i/speed") Mb/s"; good=$((good+1))
    else
      warn "$i sin enlace (cable, transceptor o equipo apagado)."
    fi
    echo "    MAC: $(cat "/sys/class/net/$i/address")"
  done
done

# 4. Mensajes del kernel
echo; echo "${C_BOLD}Últimos mensajes de $DRIVER${C_RESET}"
dmesg | grep -iE "$DRIVER|sfp" | tail -15
if dmesg | grep -qi "unsupported SFP"; then
  warn "Transceptor rechazado: usa la opción allow_unsupported_sfp=1 de $DRIVER."
fi

echo; echo "Puertos con enlace: $good"
(( good > 0 ))
