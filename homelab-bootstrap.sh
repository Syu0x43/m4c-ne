#!/usr/bin/env bash
# ==============================================================================
# m4c-ne helper - interactive setup wizard (run inside the Docker host CT)
# ==============================================================================
set -euo pipefail

VERSION="2.1"
DATA_ROOT="${DATA_ROOT:-/mnt/pve/hdd-Data}"      # Root for data dir
STACKS_DIR="${STACKS_DIR:-/opt/homelab-stacks}"  # docker-compose.yml files
TZ_REGION="${TZ_REGION:-America/Mexico_City}"
MC_MEMORY="${MC_MEMORY:-3G}"                     # Minecraft heap size
LOCAL_ROOT="${LOCAL_ROOT:-/opt/homelab-data}"    # app data fallback when the HDD is unavailable

HDD_OK=0       # 1 when DATA_ROOT is mounted and writable
HDD_MSG=""     # why the HDD is unavailable
APP_ROOT=""    # where app config/data lives (HDD apps dir, or the local fallback)

HOST_IP="localhost"
SELECTED=()
DEFER=0

# ==============================================================================
# Colors and basic helpers
# ==============================================================================
C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'; C_REV=$'\033[7m'
C_GREEN=$'\033[1;32m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[1;31m'; C_CYAN=$'\033[1;36m'

log()  { echo -e "\n${C_GREEN}[m4c-ne]${C_RESET} $1"; }
warn() { echo -e "\n${C_YELLOW}[m4c-ne/warn]${C_RESET} $1"; }
die()  { echo -e "\n${C_RED}[m4c-ne/error]${C_RESET} $1" >&2; exit 1; }

require_root() {
  if [[ "$EUID" -ne 0 ]]; then die "Run as root or with sudo."; fi
}

require_tty() {
  if [[ ! -t 0 || ! -t 1 ]]; then die "This installer needs an interactive terminal."; fi
}

detect_hdd() {
  local probe="$DATA_ROOT/.m4c-write-test"
  if ! mountpoint -q "$DATA_ROOT" 2>/dev/null; then
    HDD_MSG="$DATA_ROOT is not mounted (or set DATA_ROOT=/your/path)."
  elif ! { touch "$probe" 2>/dev/null && rm -f "$probe"; }; then
    HDD_MSG="$DATA_ROOT is mounted but not writable (check permissions / unprivileged CT mapping)."
  else
    HDD_OK=1
  fi
  if (( HDD_OK == 1 )); then APP_ROOT="$DATA_ROOT/apps"; else APP_ROOT="$LOCAL_ROOT/apps"; fi
}

# Services that keep media/content on the HDD and cannot run without it
HDD_SERVICES=" jellyfin navidrome kiwix kavita pinchflat minecraft "
needs_hdd() { [[ "$HDD_SERVICES" == *" $1 "* ]]; }
blocked()   { (( HDD_OK == 0 )) && needs_hdd "$1"; }

resolve_dir() {  # relative data dir -> absolute path
  case "$1" in
    apps/*) echo "$APP_ROOT/${1#apps/}" ;;
    *)      echo "$DATA_ROOT/$1" ;;
  esac
}

sysinfo_cpu() {
  local model threads
  model="$(awk -F: '/model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null | sed -E 's/\((R|TM)\)//g; s/ CPU//; s/ +/ /g; s/^ //')"
  threads="$(nproc 2>/dev/null || echo '?')"
  echo "${model:-unknown CPU} · ${threads} vCPU"
}

sysinfo_ram() {
  local total avail
  total="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)"
  avail="$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo)"
  echo "$(fmt_ram $(( total - avail ))) used / $(fmt_ram "$total")"
}

sysinfo_disk() {  # $1 = path
  df -h --output=avail,size "$1" 2>/dev/null | awk 'NR==2 {print $1 " free / " $2}'
}

cleanup() { printf '\033[?25h'; }

fmt_ram() {  # MB -> human readable
  local mb=$1
  if (( mb >= 1024 )); then
    printf '%d.%d GB' $((mb / 1024)) $(( (mb % 1024) * 10 / 1024 ))
  else
    printf '%d MB' "$mb"
  fi
}

# ==============================================================================
# Service registry
#   reg ID CATEGORY NAME DESCRIPTION RAM_MB DATA_DIRS URL_SUFFIX
# ==============================================================================
CATEGORIES=("Media" "Network" "Management" "Security" "Dev & IoT" "Gaming")
SERVICE_IDS=()
declare -A S_CAT S_NAME S_DESC S_RAM S_DIRS S_URL S_NOTE

reg() {
  local id=$1
  SERVICE_IDS+=("$id")
  S_CAT[$id]=$2; S_NAME[$id]=$3; S_DESC[$id]=$4
  S_RAM[$id]=$5; S_DIRS[$id]=$6; S_URL[$id]=$7
}

reg jellyfin    "Media"      "Jellyfin"      "Movies, shows and video streaming"     600 "apps/jellyfin/config apps/jellyfin/cache" ":8096"
reg navidrome   "Media"      "Navidrome"     "Music streaming (Subsonic compatible)" 100 "apps/navidrome/data" ":4533"
reg kiwix       "Media"      "Kiwix"         "Offline Wikipedia and .zim archives"   150 "kiwix" ":8082"
reg kavita      "Media"      "Kavita"        "Manga, comics and ebook reader"        250 "apps/kavita/config books/manga" ":5000"
reg pinchflat   "Media"      "Pinchflat"     "YouTube archiver (yt-dlp based)"       200 "apps/pinchflat/config media/youtube" ":8945"

reg adguard     "Network"    "AdGuard Home"  "DNS ad/tracker blocker"                100 "apps/adguard/work apps/adguard/conf" ":3000 (setup) / :8081"
reg npm         "Network"    "Nginx Proxy Manager" "Reverse proxy with web UI"       150 "apps/npm/data apps/npm/letsencrypt" ":81"

reg homepage    "Management" "Homepage"      "Dashboard / start page"                150 "apps/homepage/config" ":3001"
reg dockge      "Management" "Dockge"        "Manage compose stacks from browser"    100 "apps/dockge/data" ":5001"
reg uptimekuma  "Management" "Uptime Kuma"   "Service uptime monitor"                150 "apps/uptimekuma/data" ":3002"
reg ntfy        "Management" "ntfy"          "Push notifications to your phone"       50 "apps/ntfy/cache apps/ntfy/etc" ":8083"

reg vaultwarden "Security"   "Vaultwarden"   "Password manager (Bitwarden API)"       50 "apps/vaultwarden/data" ":8222"

reg gitea       "Dev & IoT"  "Gitea"         "Self-hosted Git service"               250 "apps/gitea/data" ":3003"
reg mosquitto   "Dev & IoT"  "Mosquitto"     "MQTT broker"                            20 "apps/mosquitto/config apps/mosquitto/data apps/mosquitto/log" ":1883 (MQTT)"

reg minecraft   "Gaming"     "Minecraft"     "Minecraft Java server"                3500 "apps/minecraft/data" ":25565"


S_NOTE[adguard]="Finish the wizard on :3000; afterwards the panel is on :8081. Keep this CT's own DNS on an external server."
S_NOTE[kiwix]="Put .zim files in $DATA_ROOT/kiwix and run the installer again if Kiwix was skipped."
S_NOTE[vaultwarden]="The web vault needs HTTPS (reverse proxy) to work outside localhost."
S_NOTE[minecraft]="Installing it means you accept the Minecraft EULA (EULA=TRUE)."

# Things this script cannot install inside a Docker CT
EXTERNAL=(
"Coolify|VM|Self-hosted PaaS (Render/Vercel alternative). Takes over ports 80/443. Use proxmox-create-vm.sh --preset coolify, then coolify-install.sh inside the VM."
"Wazuh|VM|SIEM for the pentest PC. Needs 4 vCPU / 8 GB RAM. Use proxmox-create-vm.sh --preset wazuh, then wazuh-install.sh inside the VM."
"Greenbone / OpenVAS|VM|Vulnerability scanner. Use proxmox-create-vm.sh --preset greenbone, then greenbone-install.sh inside the VM."
"Pentest lab (DVWA, Juice Shop, WebGoat, bWAPP, Metasploitable)|PC|Runs on the separate pentest PC with pentest-lab-setup.sh; isolate it with proxmox-lab-network.sh."
"pfSense + Snort/Suricata|VM|Firewall/router + IDS. Install from the ISO (GUI); best with two NICs."
"WireGuard / Tailscale|CT|VPN. Needs /dev/net/tun passed through to the CT."
)

# ==============================================================================
# TUI engine
# ==============================================================================
BUF=""
KEY=""
CHOICE=0
SHOW_FULL=0
ITEM_TYPE=(); ITEM_LABEL=(); ITEM_KEY=(); ITEM_SEL=()   # I=item, H=header, D=disabled

out() { BUF+="$*"$'\033[K\n'; }

term_size() {  # sets ROWS COLS
  local size
  size="$(stty size 2>/dev/null || echo "24 80")"
  ROWS="${size% *}"; COLS="${size#* }"
  if (( ROWS < 12 )); then ROWS=24; fi
  if (( COLS < 40 )); then COLS=80; fi
}

draw_header() {  # $1 = full | small
  if [[ "$1" == "full" ]]; then
    local art=(
      " ██    ██    ██"
      "  ██   ██   ██ "
      "   ██  ██  ██  "
      "    ████████   "
      "   ██  ██  ██  "
      "  ██   ██   ██ "
      " ██    ██    ██"
      "               "
    )
    local hdd_line txt i
    if (( HDD_OK == 1 )); then
      hdd_line="${C_DIM}data: ${DATA_ROOT}  $(sysinfo_disk "$DATA_ROOT")${C_RESET}"
    else
      hdd_line="${C_RED}data: HDD NOT AVAILABLE${C_RESET}${C_DIM} (${DATA_ROOT})${C_RESET}"
    fi
    local txt_lines=(
      "${C_BOLD}m4c-ne${C_RESET}"
      "${C_DIM}──────────────────────────────────────${C_RESET}"
      "${C_BOLD}helper${C_RESET} · setup wizard ${C_DIM}v${VERSION}${C_RESET}"
      "${C_DIM}host: $(hostname)${C_RESET}"
      "${C_DIM}cpu : $(sysinfo_cpu)${C_RESET}"
      "${C_DIM}ram : $(sysinfo_ram)${C_RESET}"
      "${C_DIM}disk: /  $(sysinfo_disk /)${C_RESET}"
      "$hdd_line"
    )
    out ""
    for ((i = 0; i < ${#art[@]}; i++)); do
      txt="${txt_lines[i]}"
      out "${C_CYAN}${art[i]}${C_RESET}   ${txt}"
    done
    out ""
  else
    local badge="HDD ok"
    if (( HDD_OK == 0 )); then badge="HDD unavailable"; fi
    out "${C_CYAN}${C_BOLD} Ж m4c-ne helper${C_RESET} ${C_DIM}v${VERSION} | ${badge}${C_RESET}"
    out ""
  fi
}

read_key() {
  local k="" rest=""
  IFS= read -rsn1 k || { KEY=QUIT; return 0; }
  if [[ "$k" == $'\033' ]]; then
    IFS= read -rsn2 -t 0.1 rest || true
    k+="$rest"
  fi
  case "$k" in
    $'\033[A'|k) KEY=UP ;;
    $'\033[B'|j) KEY=DOWN ;;
    ' ')         KEY=SPACE ;;
    '')          KEY=ENTER ;;
    a|A)         KEY=ALL ;;
    n|N)         KEY=NONE ;;
    q|Q|$'\033') KEY=QUIT ;;
    *)           KEY=OTHER ;;
  esac
}

pause() {
  printf '\n%s' "${1:-Press any key to continue...}"
  IFS= read -rsn1 _ || true
}

# Single choice menu: choose_one "Title" "opt 1" "opt 2" ...  -> CHOICE (index)
choose_one() {
  local title=$1; shift
  local opts=("$@") n=$# cur=0 i
  while :; do
    BUF=$'\033[H'
    if (( SHOW_FULL == 1 )); then draw_header full; else draw_header small; fi
    out "${C_BOLD}${title}${C_RESET}"
    out ""
    for ((i = 0; i < n; i++)); do
      if (( i == cur )); then
        out "  ${C_REV} > ${opts[i]} ${C_RESET}"
      else
        out "      ${opts[i]}"
      fi
    done
    out ""
    out "${C_DIM} [↑/↓] move   [enter] select   [q] quit${C_RESET}"
    printf '%s\033[J' "$BUF"

    read_key
    case "$KEY" in
      UP)    cur=$(( (cur - 1 + n) % n )) ;;
      DOWN)  cur=$(( (cur + 1) % n )) ;;
      ENTER) CHOICE=$cur; return 0 ;;
      QUIT)  return 1 ;;
    esac
  done
}

# Multi-select over ITEM_* arrays. Returns 0 on confirm, 1 on back.
multiselect() {
  local title=$1 hint=$2
  local total=${#ITEM_TYPE[@]} cursor=-1 top=0 i n view count mark text
  for ((i = 0; i < total; i++)); do
    if [[ "${ITEM_TYPE[i]}" == "I" ]]; then cursor=$i; break; fi
  done
  if (( cursor < 0 )); then return 1; fi

  while :; do
    term_size
    view=$(( ROWS - 9 ))
    if (( view < 4 )); then view=4; fi

    if (( cursor < top )); then top=$cursor; fi
    if (( cursor >= top + view )); then top=$(( cursor - view + 1 )); fi
    if (( cursor > 0 )) && [[ "${ITEM_TYPE[cursor-1]}" == "H" ]] && (( top > cursor - 1 )); then
      top=$(( cursor - 1 ))
    fi

    count=0
    for ((i = 0; i < total; i++)); do
      if [[ "${ITEM_TYPE[i]}" == "I" && "${ITEM_SEL[i]}" -eq 1 ]]; then count=$((count + 1)); fi
    done

    BUF=$'\033[H'
    draw_header small
    out "${C_BOLD}${title}${C_RESET}"
    out "${C_DIM}${hint}${C_RESET}"
    out ""
    for ((i = top; i < top + view && i < total; i++)); do
      text="${ITEM_LABEL[i]:0:$((COLS - 12))}"
      case "${ITEM_TYPE[i]}" in
        H) out "  ${C_CYAN}── ${text} ──${C_RESET}" ;;
        D) out "  ${C_DIM}  [-] ${text}${C_RESET}" ;;
        I)
          mark="[ ]"
          if (( ITEM_SEL[i] == 1 )); then mark="[x]"; fi
          if (( i == cursor )); then
            out "  ${C_REV}> ${mark} ${text}${C_RESET}"
          else
            out "    ${mark} ${text}"
          fi
          ;;
      esac
    done
    out ""
    out "${C_DIM} Selected: ${count}   [↑/↓] move  [space] toggle  [a] all  [n] none  [enter] confirm  [q] back${C_RESET}"
    printf '%s\033[J' "$BUF"

    read_key
    case "$KEY" in
      UP)
        n=$cursor
        while (( n > 0 )); do
          n=$((n - 1))
          if [[ "${ITEM_TYPE[n]}" == "I" ]]; then cursor=$n; break; fi
        done
        ;;
      DOWN)
        n=$cursor
        while (( n < total - 1 )); do
          n=$((n + 1))
          if [[ "${ITEM_TYPE[n]}" == "I" ]]; then cursor=$n; break; fi
        done
        ;;
      SPACE) ITEM_SEL[cursor]=$(( 1 - ITEM_SEL[cursor] )) ;;
      ALL)
        for ((i = 0; i < total; i++)); do
          if [[ "${ITEM_TYPE[i]}" == "I" ]]; then ITEM_SEL[i]=1; fi
        done
        ;;
      NONE)
        for ((i = 0; i < total; i++)); do
          if [[ "${ITEM_TYPE[i]}" == "I" ]]; then ITEM_SEL[i]=0; fi
        done
        ;;
      ENTER) return 0 ;;
      QUIT)  return 1 ;;
    esac
  done
}

# ------------------------------------------------------------------------------
# List builders
# ------------------------------------------------------------------------------
service_label() {
  printf '%-20s %-38s %8s' "${S_NAME[$1]}" "${S_DESC[$1]}" "$(fmt_ram "${S_RAM[$1]}")"
}

build_category_list() {
  ITEM_TYPE=(); ITEM_LABEL=(); ITEM_KEY=(); ITEM_SEL=()
  local cat id names ram count total
  for cat in "${CATEGORIES[@]}"; do
    names=""; ram=0; count=0; total=0
    for id in "${SERVICE_IDS[@]}"; do
      if [[ "${S_CAT[$id]}" == "$cat" ]]; then
        total=$(( total + 1 ))
        if blocked "$id"; then continue; fi
        names+="${names:+, }${S_NAME[$id]}"
        ram=$(( ram + S_RAM[$id] ))
        count=$(( count + 1 ))
      fi
    done
    if (( count == 0 )); then
      ITEM_TYPE+=("D")
      ITEM_LABEL+=("$(printf '%-11s %2d svc  needs the HDD (unavailable)' "$cat" "$total")")
    else
      ITEM_TYPE+=("I")
      if (( count < total )); then names+="  (+$(( total - count )) need the HDD)"; fi
      ITEM_LABEL+=("$(printf '%-11s %2d svc  ~%-8s %s' "$cat" "$count" "$(fmt_ram "$ram")" "$names")")
    fi
    ITEM_KEY+=("$cat")
    ITEM_SEL+=(0)
  done
}

# build_service_list PRESELECT(1|0) [WITH_EXTERNAL(1|0)] CATEGORY...
build_service_list() {
  local presel=$1 external=$2; shift 2
  ITEM_TYPE=(); ITEM_LABEL=(); ITEM_KEY=(); ITEM_SEL=()
  local cat id entry
  for cat in "$@"; do
    ITEM_TYPE+=("H"); ITEM_LABEL+=("$cat"); ITEM_KEY+=(""); ITEM_SEL+=(0)
    for id in "${SERVICE_IDS[@]}"; do
      if [[ "${S_CAT[$id]}" == "$cat" ]]; then
        if blocked "$id"; then
          ITEM_TYPE+=("D"); ITEM_LABEL+=("$(printf '%-20s needs the HDD (unavailable)' "${S_NAME[$id]}")"); ITEM_KEY+=("$id"); ITEM_SEL+=(0)
        else
          ITEM_TYPE+=("I"); ITEM_LABEL+=("$(service_label "$id")"); ITEM_KEY+=("$id"); ITEM_SEL+=("$presel")
        fi
      fi
    done
  done
  if (( external == 1 )); then
    ITEM_TYPE+=("H"); ITEM_LABEL+=("Needs its own CT/VM/PC (not installable here)"); ITEM_KEY+=(""); ITEM_SEL+=(0)
    for entry in "${EXTERNAL[@]}"; do
      ITEM_TYPE+=("D")
      ITEM_LABEL+=("$(printf '%-24s [%s]' "${entry%%|*}" "$(echo "$entry" | cut -d'|' -f2)")")
      ITEM_KEY+=(""); ITEM_SEL+=(0)
    done
  fi
}

collect_selected() {
  SELECTED=()
  local i
  for ((i = 0; i < ${#ITEM_TYPE[@]}; i++)); do
    if [[ "${ITEM_TYPE[i]}" == "I" && "${ITEM_SEL[i]}" -eq 1 ]]; then
      SELECTED+=("${ITEM_KEY[i]}")
    fi
  done
}

is_selected() {
  local s
  for s in "${SELECTED[@]}"; do
    if [[ "$s" == "$1" ]]; then return 0; fi
  done
  return 1
}

# ------------------------------------------------------------------------------
# Screens
# ------------------------------------------------------------------------------
show_external() {
  local entry name kind desc
  BUF=$'\033[H'
  draw_header small
  out "${C_BOLD}Services that need their own CT or VM${C_RESET}"
  out "${C_DIM}This installer only deploys Docker services inside this CT.${C_RESET}"
  out ""
  for entry in "${EXTERNAL[@]}"; do
    name="${entry%%|*}"
    kind="$(echo "$entry" | cut -d'|' -f2)"
    desc="$(echo "$entry" | cut -d'|' -f3-)"
    out "  ${C_CYAN}${name}${C_RESET} ${C_DIM}[${kind}]${C_RESET}"
    out "    ${desc}"
  done
  out ""
  out "${C_DIM}Tip: you can run this same script in another CT to install other Docker services there.${C_RESET}"
  printf '%s\033[J' "$BUF"
  pause
}

confirm_install() {
  local id total=0 mem ans
  BUF=$'\033[H'
  draw_header small
  out "${C_BOLD}Installation summary${C_RESET}"
  out ""
  for id in "${SELECTED[@]}"; do
    out "  - $(service_label "$id")"
    total=$(( total + S_RAM[$id] ))
  done
  mem="$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)"
  out ""
  out "  Estimated RAM: ~$(fmt_ram "$total")   |   Memory visible to this CT: $(fmt_ram "${mem:-0}")"
  if (( total * 100 > ${mem:-0} * 70 )); then
    out "  ${C_YELLOW}Warning: that is above 70% of this CT's memory.${C_RESET}"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    out "  ${C_YELLOW}Docker is not installed and will be installed first.${C_RESET}"
  fi
  if (( HDD_OK == 1 )); then
    out "  ${C_DIM}App data: ${APP_ROOT}${C_RESET}"
  else
    out "  ${C_YELLOW}HDD unavailable: app data will be stored on the local disk in ${APP_ROOT}.${C_RESET}"
  fi
  if is_selected minecraft; then
    out "  ${C_YELLOW}Minecraft: installing it means you accept the Minecraft EULA.${C_RESET}"
  fi
  if is_selected adguard; then
    out "  ${C_DIM}AdGuard: port 53 will be checked before deploying.${C_RESET}"
  fi
  out ""
  printf '%s\033[J' "$BUF"
  printf '\033[?25h'
  read -rp " Proceed? [y/N] " ans || ans="n"
  printf '\033[?25l'
  [[ "$ans" == "y" || "$ans" == "Y" ]]
}

show_hdd_notice() {
  if (( HDD_OK == 1 )); then return 0; fi
  local id
  BUF=$'\033[H'
  draw_header small
  out "${C_RED}[m4c-ne/error]${C_RESET} ${HDD_MSG}"
  out ""
  out "  The installer will still open, but these services are disabled (they need the HDD):"
  for id in "${SERVICE_IDS[@]}"; do
    if needs_hdd "$id"; then out "    - ${S_NAME[$id]}"; fi
  done
  out ""
  out "  Everything else can be installed; its data will go to ${LOCAL_ROOT} on the local disk."
  out "  Mount the disk and run the installer again to enable the rest."
  printf '%s\033[J' "$BUF"
  pause
}

# ------------------------------------------------------------------------------
# Flows
# ------------------------------------------------------------------------------
flow_category() {
  local cats=() i
  while :; do
    build_category_list
    multiselect "Select categories" "Pick whole categories. You can exclude single services in the next step." || return 1
    cats=()
    for ((i = 0; i < ${#ITEM_TYPE[@]}; i++)); do
      if [[ "${ITEM_SEL[i]}" -eq 1 ]]; then cats+=("${ITEM_KEY[i]}"); fi
    done
    if (( ${#cats[@]} == 0 )); then pause "Nothing selected. Press any key..."; continue; fi

    build_service_list 1 0 "${cats[@]}"
    if multiselect "Review services" "Everything is checked. Uncheck the services you want to exclude."; then
      collect_selected
      if (( ${#SELECTED[@]} == 0 )); then pause "Nothing selected. Press any key..."; continue; fi
      if confirm_install; then return 0; fi
    fi
  done
}

flow_manual() {
  while :; do
    build_service_list 0 1 "${CATEGORIES[@]}"
    multiselect "Manual selection" "Check the services you want to install one by one." || return 1
    collect_selected
    if (( ${#SELECTED[@]} == 0 )); then pause "Nothing selected. Press any key..."; continue; fi
    if confirm_install; then return 0; fi
  done
}

# ==============================================================================
# Prerequisites
# ==============================================================================
install_docker() {
  local distro
  distro="$(. /etc/os-release && echo "$ID")"
  if [[ "$distro" != "debian" && "$distro" != "ubuntu" ]]; then
    die "Unsupported distro '$distro' for automatic Docker install."
  fi

  log "Updating package lists and installing dependencies..."
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl gnupg lsb-release git jq htop

  log "Installing Docker..."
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

ensure_docker() {
  if ! command -v docker >/dev/null 2>&1; then install_docker; fi
  docker compose version >/dev/null 2>&1 || die "Docker Compose plugin is not available."
}

setup_folders() {
  log "Creating folders (stacks: $STACKS_DIR, app data: $APP_ROOT)..."
  local id d
  mkdir -p "$STACKS_DIR" "$APP_ROOT"

  if (( HDD_OK == 1 )); then
    mkdir -p \
      "$DATA_ROOT/media/movies" "$DATA_ROOT/media/shows" \
      "$DATA_ROOT/media/youtube" "$DATA_ROOT/media/music" \
      "$DATA_ROOT/books" "$DATA_ROOT/kiwix" "$DATA_ROOT/backups"
    chmod 775 "$DATA_ROOT/media" "$DATA_ROOT/books" "$DATA_ROOT/kiwix" "$DATA_ROOT/backups"
  fi

  for id in "${SELECTED[@]}"; do
    for d in ${S_DIRS[$id]}; do
      mkdir -p "$(resolve_dir "$d")"
    done
  done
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
# Pre-deploy hooks (optional, per service)
# ==============================================================================
pre_adguard() {
  check_port_53
}

pre_kiwix() {
  if ! compgen -G "$DATA_ROOT/kiwix/*.zim" >/dev/null; then
    warn "No .zim files in $DATA_ROOT/kiwix. Kiwix config is written but the container was not started."
    DEFER=1
  fi
}

pre_mosquitto() {
  local conf="$APP_ROOT/mosquitto/config/mosquitto.conf"
  if [[ ! -f "$conf" ]]; then
    cat > "$conf" <<'EOF'
persistence true
persistence_location /mosquitto/data/
log_dest stdout
listener 1883 0.0.0.0
allow_anonymous true
EOF
  fi
  chown -R 1883:1883 "$APP_ROOT/mosquitto/data" "$APP_ROOT/mosquitto/log"
}

# ==============================================================================
# Compose generators (one per service, print YAML to stdout)
# ==============================================================================
compose_jellyfin() { cat <<EOF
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
      - "$APP_ROOT/jellyfin/config:/config"
      - "$APP_ROOT/jellyfin/cache:/cache"
      - "$DATA_ROOT/media:/media"
EOF
}

compose_navidrome() { cat <<EOF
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
      - "$APP_ROOT/navidrome/data:/data"
EOF
}

compose_kiwix() { cat <<EOF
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
}

compose_kavita() { cat <<EOF
services:
  kavita:
    image: jvmilazz0/kavita:latest
    container_name: kavita
    restart: unless-stopped
    environment:
      - TZ=$TZ_REGION
    ports:
      - "5000:5000"
    volumes:
      - "$DATA_ROOT/books:/books"
      - "$APP_ROOT/kavita/config:/kavita/config"
EOF
}

compose_pinchflat() { cat <<EOF
services:
  pinchflat:
    image: ghcr.io/kieraneglin/pinchflat:latest
    container_name: pinchflat
    restart: unless-stopped
    environment:
      - TZ=$TZ_REGION
    ports:
      - "8945:8945"
    volumes:
      - "$APP_ROOT/pinchflat/config:/config"
      - "$DATA_ROOT/media/youtube:/downloads"
EOF
}

compose_adguard() { cat <<EOF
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
      - "$APP_ROOT/adguard/work:/opt/adguardhome/work"
      - "$APP_ROOT/adguard/conf:/opt/adguardhome/conf"
EOF
}

compose_npm() { cat <<EOF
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
      - "$APP_ROOT/npm/data:/data"
      - "$APP_ROOT/npm/letsencrypt:/etc/letsencrypt"
EOF
}

compose_homepage() { cat <<EOF
services:
  homepage:
    image: ghcr.io/gethomepage/homepage:latest
    container_name: homepage
    restart: unless-stopped
    environment:
      - TZ=$TZ_REGION
      - HOMEPAGE_ALLOWED_HOSTS=$HOST_IP:3001,localhost:3001
    ports:
      - "3001:3000"
    volumes:
      - "$APP_ROOT/homepage/config:/app/config"
EOF
}

compose_dockge() { cat <<EOF
services:
  dockge:
    image: louislam/dockge:1
    container_name: dockge
    restart: unless-stopped
    environment:
      - DOCKGE_STACKS_DIR=$STACKS_DIR
    ports:
      - "5001:5001"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - "$APP_ROOT/dockge/data:/app/data"
      - "$STACKS_DIR:$STACKS_DIR"
EOF
}

compose_uptimekuma() { cat <<EOF
services:
  uptime-kuma:
    image: louislam/uptime-kuma:1
    container_name: uptime-kuma
    restart: unless-stopped
    ports:
      - "3002:3001"
    volumes:
      - "$APP_ROOT/uptimekuma/data:/app/data"
EOF
}

compose_ntfy() { cat <<EOF
services:
  ntfy:
    image: binwiederhier/ntfy:latest
    container_name: ntfy
    restart: unless-stopped
    command: serve
    environment:
      - TZ=$TZ_REGION
      - NTFY_BASE_URL=http://$HOST_IP:8083
      - NTFY_CACHE_FILE=/var/cache/ntfy/cache.db
    ports:
      - "8083:80"
    volumes:
      - "$APP_ROOT/ntfy/cache:/var/cache/ntfy"
      - "$APP_ROOT/ntfy/etc:/etc/ntfy"
EOF
}

compose_vaultwarden() { cat <<EOF
services:
  vaultwarden:
    image: vaultwarden/server:latest
    container_name: vaultwarden
    restart: unless-stopped
    environment:
      - SIGNUPS_ALLOWED=true
    ports:
      - "8222:80"
    volumes:
      - "$APP_ROOT/vaultwarden/data:/data"
EOF
}

compose_gitea() { cat <<EOF
services:
  gitea:
    image: gitea/gitea:latest
    container_name: gitea
    restart: unless-stopped
    environment:
      - USER_UID=1000
      - USER_GID=1000
      - TZ=$TZ_REGION
    ports:
      - "3003:3000"
      - "2222:22"
    volumes:
      - "$APP_ROOT/gitea/data:/data"
EOF
}

compose_mosquitto() { cat <<EOF
services:
  mosquitto:
    image: eclipse-mosquitto:2
    container_name: mosquitto
    restart: unless-stopped
    ports:
      - "1883:1883"
    volumes:
      - "$APP_ROOT/mosquitto/config:/mosquitto/config"
      - "$APP_ROOT/mosquitto/data:/mosquitto/data"
      - "$APP_ROOT/mosquitto/log:/mosquitto/log"
EOF
}

compose_minecraft() { cat <<EOF
services:
  minecraft:
    image: itzg/minecraft-server:latest
    container_name: minecraft
    restart: unless-stopped
    tty: true
    stdin_open: true
    environment:
      EULA: "TRUE"
      MEMORY: "$MC_MEMORY"
      TZ: "$TZ_REGION"
    ports:
      - "25565:25565"
    volumes:
      - "$APP_ROOT/minecraft/data:/data"
EOF
}

# ==============================================================================
# Deployment
# ==============================================================================
# Returns: 0 = deployed, 1 = failed, 2 = config written but not started
deploy_service() {
  local id=$1 dir file
  dir="$STACKS_DIR/$id"
  file="$dir/docker-compose.yml"
  DEFER=0

  if blocked "$id"; then
    warn "${S_NAME[$id]} needs the HDD, which is unavailable. Skipped."
    return 1
  fi

  if declare -F "pre_$id" >/dev/null; then
    "pre_$id" || return 1
  fi

  mkdir -p "$dir" || return 1
  if [[ -f "$file" ]]; then cp -f "$file" "$file.bak"; fi
  "compose_$id" > "$file" || return 1

  if (( DEFER == 1 )); then
    DEFER=0
    return 2
  fi
  docker compose -f "$file" up -d || return 1
}

run_install() {
  local id rc ok=() failed=() skipped=()

  printf '\033[?25h'
  clear
  ensure_docker
  setup_folders

  for id in "${SELECTED[@]}"; do
    log "Deploying ${S_NAME[$id]}..."
    rc=0
    deploy_service "$id" || rc=$?
    case "$rc" in
      0) ok+=("$id") ;;
      2) skipped+=("$id") ;;
      *) failed+=("$id"); warn "${S_NAME[$id]} failed. Check the output above." ;;
    esac
  done

  echo
  echo "${C_BOLD}==================== Summary ====================${C_RESET}"
  if (( ${#ok[@]} > 0 )); then
    echo "${C_GREEN}Deployed:${C_RESET}"
    for id in "${ok[@]}"; do
      printf '  %-22s http://%s%s\n' "${S_NAME[$id]}" "$HOST_IP" "${S_URL[$id]}"
    done
  fi
  if (( ${#skipped[@]} > 0 )); then
    echo "${C_YELLOW}Configured but not started:${C_RESET}"
    for id in "${skipped[@]}"; do echo "  ${S_NAME[$id]}"; done
  fi
  if (( ${#failed[@]} > 0 )); then
    echo "${C_RED}Failed:${C_RESET}"
    for id in "${failed[@]}"; do echo "  ${S_NAME[$id]}"; done
  fi

  local noted=0
  for id in "${ok[@]}" "${skipped[@]}"; do
    if [[ -n "${S_NOTE[$id]:-}" ]]; then
      if (( noted == 0 )); then echo; echo "${C_BOLD}Notes:${C_RESET}"; noted=1; fi
      echo "  ${S_NAME[$id]}: ${S_NOTE[$id]}"
    fi
  done

  echo
  log "Done. Run 'docker ps' to verify the running containers."
  if (( ${#failed[@]} > 0 )); then return 1; fi
}

# ==============================================================================
# Main
# ==============================================================================
main() {
  require_root
  require_tty
  detect_hdd
  HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  HOST_IP="${HOST_IP:-localhost}"

  trap cleanup EXIT
  printf '\033[?25l'
  show_hdd_notice

  local picked=0
  while (( picked == 0 )); do
    SHOW_FULL=1
    if ! choose_one "What would you like to do?" \
        "Install by category" \
        "Install services manually" \
        "Services that need their own CT/VM/PC" \
        "Quit"; then
      exit 0
    fi
    SHOW_FULL=0
    case "$CHOICE" in
      0) if flow_category; then picked=1; fi ;;
      1) if flow_manual;   then picked=1; fi ;;
      2) show_external ;;
      3) exit 0 ;;
    esac
  done

  run_install
}

# Run only when executed directly (allows sourcing for tests)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
