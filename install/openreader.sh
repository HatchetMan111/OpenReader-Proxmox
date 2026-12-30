#!/usr/bin/env bash
# =============================================================================
#  📄🔊 OpenReader – Proxmox VE One-Click-Installer (LXC, Docker Compose)
#  Repo:     https://github.com/HatchetMan111/OpenReader-Proxmox
#  Upstream: https://github.com/richardr1126/openreader (MIT)
#
#  Erstellt einen unprivilegierten Debian-13-LXC und installiert darin
#  OpenReader v5: Read-along-Dokumentenleser mit Text-to-Speech für EPUB, PDF,
#  TXT, MD und DOCX, synchronem Wort-Highlighting und Audiobook-Export
#  (M4B/MP3). Web-UI auf Port 3003, Compute-Worker (Playback-Audio) auf 8081.
#
#  Stack im Container: Docker CE + Compose mit den gepinnten offiziellen
#  GHCR-Images (ghcr.io/richardr1126/openreader:<release> und
#  ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4). OpenReader bringt SQLite,
#  SeaweedFS (S3) und NATS JetStream eingebettet mit; Daten liegen als
#  Bind-Mount unter /opt/openreader/data.
#
#  Aufruf (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)"
#
#  Optionen (hinter dem schließenden Anführungszeichen bzw. mit --):
#    --id 150 --cores 4 --memory 4096 --disk 12 --ip 192.168.1.50/24 --gateway 192.168.1.1
#    --email admin@example.de --version v5.8.1 --port 3003 --worker-port 8081
#    --update | --status | --uninstall [--yes] | --force | --debug | --non-interactive
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen in Kommentaren/Ausgaben sind Absicht
set -Eeuo pipefail

# ── Konstanten ──────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="OpenReader"
APP_SLUG="openreader"
UPSTREAM_URL="https://github.com/richardr1126/openreader"
REPO_URL="https://github.com/HatchetMan111/OpenReader-Proxmox"
RAW_URL="https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh"
RELEASES_URL="https://api.github.com/repos/richardr1126/openreader/releases/latest"
FALLBACK_VERSION="v5.8.1"
KOKORO_IMAGE="ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4"
APP_DIR="/opt/openreader"
DATA_DIR="/opt/openreader/data"
SERVICE_NAME="openreader"
DEFAULT_TEMPLATE_STORAGE="local"
ONE_LINER='bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)"'

# ── Optionen (per Umgebungsvariable vorbelegbar, per Flag überschreibbar) ───
OPT_ID="${CTID:-}"
OPT_CORES="${CPU:-}"
OPT_MEMORY="${RAM:-${MEMORY:-}}"
OPT_DISK="${DISK:-}"
OPT_SWAP="${SWAP:-}"
OPT_BRIDGE="${BRIDGE:-}"
OPT_UNPRIV="${UNPRIV:-}"
OPT_STORAGE="${STORAGE:-}"
OPT_TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-}"
OPT_IP="${STATIC_IP:-}"
OPT_GATEWAY="${GATEWAY:-}"
OPT_CT_PASSWORD="${CT_PASSWORD:-}"
OPT_ADMIN_EMAIL="${ADMIN_EMAIL:-}"
OPT_ADMIN_PASSWORD="${APP_PASSWORD:-}"
OPT_VERSION="${APP_VERSION:-}"
OPT_PORT="${PORT:-}"
OPT_WORKER_PORT="${WORKER_PORT:-}"

# ── Zustand ─────────────────────────────────────────────────────────────────
ACTION="install"
FORCE=0
ASSUME_YES=0
NON_INTERACTIVE=0
DEBUG=0
CURRENT_STAGE="Initialisierung"
LOG_FILE="${OPENREADER_LOG_FILE:-/tmp/openreader-install-$(date +%Y%m%d-%H%M%S).log}"
TMP_DIR=""
TEMPLATE_VOLID=""
CT_IP=""
CTID=""
CPU=4
RAM=4096
DISK=20
SWAP=2048
BRIDGE="vmbr0"
UNPRIV=1
STATIC_IP=""
GATEWAY=""
CT_PASSWORD=""
STORAGE=""
TEMPLATE_STORAGE="$DEFAULT_TEMPLATE_STORAGE"
ADMIN_EMAIL="admin@openreader.local"
APP_PASSWORD=""
TARGET_VERSION=""
APP_PORT=3003
WORKER_PORT=8081
ONNX_THREADS=4
ENV_CONTENT=""
ENV_HASH_BEFORE=""

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

# Vollständige Fehlerkette statt nur der letzten Zeile.
on_error() {
  local exit_code=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf 'Logdatei  : %s\n' "$LOG_FILE"
    printf '%s\n' '------------------------------------------------'
    tail -n 25 "$LOG_FILE" 2>/dev/null || true
    printf '================================================\n'
    printf 'Für den vollen Trace erneut mit --debug starten.\n'
  } >&2
}
cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}

usage() {
  cat <<EOF
${APP_NAME}-Installer ${INSTALLER_VERSION} für Proxmox VE (LXC + Docker Compose)

  bash openreader.sh [Optionen]

Optionen:
  --id <CTID>            Container-ID (Standard: nächste freie ID)
  --cores <n>            vCPU-Kerne (Standard: ${CPU})
  --memory <MB>          RAM in MB (Standard: ${RAM})
  --disk <GB>            Disk in GB (Standard: ${DISK})
  --swap <MB>            Swap in MB (Standard: ${SWAP})
  --bridge <br>          Netzwerk-Bridge (Standard: ${BRIDGE})
  --ip <CIDR>            Statische IP statt DHCP, z. B. 192.168.1.50/24
  --gateway <IP>         Gateway (nur mit --ip)
  --unprivileged / --privileged
                         Container-Typ (Standard: unprivileged)
  --storage <name>       Rootfs-Storage (Standard: automatisch, Thin-Pool mit Reserve)
  --template-storage <n> Template-Storage (Standard: ${DEFAULT_TEMPLATE_STORAGE})
  --email <adresse>      Admin-E-Mail für den ersten Administrator
                         (Standard: ${ADMIN_EMAIL})
  --version <tag>        OpenReader-Image-Version, z. B. v5.8.1 oder latest
                         (Standard: neuestes GitHub-Release)
  --port <port>          Web-Port der UI (Standard: ${APP_PORT})
  --worker-port <port>   Port des Compute-Workers / Playback-Audio (Standard: ${WORKER_PORT})
  --update               Vorhandene Installation aktualisieren
  --status               Zustand der bestehenden Installation anzeigen
  --uninstall            Container inkl. Daten entfernen (mit --yes ohne Rückfrage)
  --force, -f            Bestehenden eigenen Container löschen und neu installieren
  --yes, -y              Rückfragen automatisch mit ja beantworten
  --debug, -x            Bash-Trace (set -x) für vollständige Fehlersuche
  --non-interactive      Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help             Diese Hilfe

Umgebungsvariablen: CTID CPU RAM DISK SWAP BRIDGE UNPRIV STORAGE TEMPLATE_STORAGE
                    STATIC_IP GATEWAY CT_PASSWORD ADMIN_EMAIL APP_PASSWORD
                    APP_VERSION PORT WORKER_PORT
  APP_PASSWORD ist das Initial-Passwort des ersten Administrators (mind. 16 Zeichen,
  Pflicht von OpenReader). Ohne Angabe wird ein 32-stelliges Passwort generiert und
  in der Zusammenfassung einmal angezeigt. Änderung danach in der Web-UI:
  Settings → Account (erst dann erscheint der Admin-Tab).

Einzeiler:
  ${ONE_LINER}
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
# `bash -c "$(wget …)" --id 150` setzt $0 auf "--id" (und $1 auf "150") –
# `bash -c "$(wget …)" -- --update` setzt $0 auf "--" und $1 auf "--update".
parse_args() {
  local -a args=()
  if [[ "$0" == -* && "$0" != "--" ]]; then
    args+=("$0")
  fi
  args+=("$@")
  local i=0 a
  while (( i < ${#args[@]} )); do
    a="${args[i]:-}"
    case "$a" in
      ""|"--"|"\""|"'"|"“"|"”") ;;
      --id) i=$((i + 1)); OPT_ID="${args[i]:-}" ;;
      --id=*) OPT_ID="${a#*=}" ;;
      --cores|--cpu) i=$((i + 1)); OPT_CORES="${args[i]:-}" ;;
      --cores=*|--cpu=*) OPT_CORES="${a#*=}" ;;
      --memory|--ram) i=$((i + 1)); OPT_MEMORY="${args[i]:-}" ;;
      --memory=*|--ram=*) OPT_MEMORY="${a#*=}" ;;
      --disk) i=$((i + 1)); OPT_DISK="${args[i]:-}" ;;
      --disk=*) OPT_DISK="${a#*=}" ;;
      --swap) i=$((i + 1)); OPT_SWAP="${args[i]:-}" ;;
      --swap=*) OPT_SWAP="${a#*=}" ;;
      --bridge) i=$((i + 1)); OPT_BRIDGE="${args[i]:-}" ;;
      --bridge=*) OPT_BRIDGE="${a#*=}" ;;
      --ip|--static-ip) i=$((i + 1)); OPT_IP="${args[i]:-}" ;;
      --ip=*|--static-ip=*) OPT_IP="${a#*=}" ;;
      --gateway) i=$((i + 1)); OPT_GATEWAY="${args[i]:-}" ;;
      --gateway=*) OPT_GATEWAY="${a#*=}" ;;
      --storage) i=$((i + 1)); OPT_STORAGE="${args[i]:-}" ;;
      --storage=*) OPT_STORAGE="${a#*=}" ;;
      --template-storage) i=$((i + 1)); OPT_TEMPLATE_STORAGE="${args[i]:-}" ;;
      --template-storage=*) OPT_TEMPLATE_STORAGE="${a#*=}" ;;
      --email|--admin-email) i=$((i + 1)); OPT_ADMIN_EMAIL="${args[i]:-}" ;;
      --email=*|--admin-email=*) OPT_ADMIN_EMAIL="${a#*=}" ;;
      --version) i=$((i + 1)); OPT_VERSION="${args[i]:-}" ;;
      --version=*) OPT_VERSION="${a#*=}" ;;
      --port) i=$((i + 1)); OPT_PORT="${args[i]:-}" ;;
      --port=*) OPT_PORT="${a#*=}" ;;
      --worker-port) i=$((i + 1)); OPT_WORKER_PORT="${args[i]:-}" ;;
      --worker-port=*) OPT_WORKER_PORT="${a#*=}" ;;
      --unprivileged) OPT_UNPRIV=1 ;;
      --privileged) OPT_UNPRIV=0 ;;
      --update) ACTION="update" ;;
      --status) ACTION="status" ;;
      --uninstall) ACTION="uninstall" ;;
      --force|-f) FORCE=1 ;;
      --yes|-y) ASSUME_YES=1 ;;
      --debug|-x) DEBUG=1 ;;
      --non-interactive) NON_INTERACTIVE=1 ;;
      -h|--help) usage; exit 0 ;;
      *) msg_err "Unbekannte Option: $a"; usage >&2; exit 1 ;;
    esac
    i=$((i + 1))
  done
}

# ── Hilfsfunktionen ─────────────────────────────────────────────────────────
is_uint() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }

valid_ipv4() {
  local ip=$1 o
  local -a parts=()
  IFS=. read -r -a parts <<< "$ip"
  (( ${#parts[@]} == 4 )) || return 1
  for o in "${parts[@]}"; do
    [[ "$o" =~ ^[0-9]{1,3}$ ]] || return 1
    (( 10#$o <= 255 )) || return 1
  done
  return 0
}

gen_password() { # $1 = Bytes (hex, 2 Zeichen je Byte)
  local bytes="${1:-12}"
  openssl rand -hex "$bytes" 2>/dev/null || printf '%s%s' "$(date +%s%N)" "$RANDOM" | sha256sum | cut -c1-32
}

apply_runtime_defaults() {
  [[ -n "$OPT_ID" ]] && CTID="$OPT_ID"
  [[ -n "$OPT_CORES" ]] && CPU="$OPT_CORES"
  [[ -n "$OPT_MEMORY" ]] && RAM="$OPT_MEMORY"
  [[ -n "$OPT_DISK" ]] && DISK="$OPT_DISK"
  [[ -n "$OPT_SWAP" ]] && SWAP="$OPT_SWAP"
  [[ -n "$OPT_BRIDGE" ]] && BRIDGE="$OPT_BRIDGE"
  [[ -n "$OPT_UNPRIV" ]] && UNPRIV="$OPT_UNPRIV"
  [[ -n "$OPT_STORAGE" ]] && STORAGE="$OPT_STORAGE"
  [[ -n "$OPT_TEMPLATE_STORAGE" ]] && TEMPLATE_STORAGE="$OPT_TEMPLATE_STORAGE"
  [[ -n "$OPT_IP" ]] && STATIC_IP="$OPT_IP"
  [[ -n "$OPT_GATEWAY" ]] && GATEWAY="$OPT_GATEWAY"
  [[ -n "$OPT_CT_PASSWORD" ]] && CT_PASSWORD="$OPT_CT_PASSWORD"
  [[ -n "$OPT_ADMIN_EMAIL" ]] && ADMIN_EMAIL="$OPT_ADMIN_EMAIL"
  [[ -n "$OPT_ADMIN_PASSWORD" ]] && APP_PASSWORD="$OPT_ADMIN_PASSWORD"
  [[ -n "$OPT_VERSION" ]] && TARGET_VERSION="$OPT_VERSION"
  [[ -n "$OPT_PORT" ]] && APP_PORT="$OPT_PORT"
  [[ -n "$OPT_WORKER_PORT" ]] && WORKER_PORT="$OPT_WORKER_PORT"
  return 0
}

normalize_version() {
  local v="$1"
  case "$v" in
    latest) printf 'latest' ;;
    v*) printf '%s' "$v" ;;
    *) printf 'v%s' "$v" ;;
  esac
}

resolve_latest_version() {
  local json tag
  json=$(curl -fsSL --max-time 20 "$RELEASES_URL" 2>/dev/null || true)
  tag=$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  case "$tag" in
    v[0-9]*) ;;
    [0-9]*) tag="v${tag}" ;;
    *) tag="" ;;
  esac
  if [[ "$tag" =~ ^v[0-9]+\.[0-9]+(\.[0-9]+)?(-[A-Za-z0-9.]+)?$ ]]; then
    printf '%s' "$tag"
  fi
}

resolve_target_version() {
  if [[ -n "$TARGET_VERSION" ]]; then
    normalize_version "$TARGET_VERSION"
    return 0
  fi
  local tag
  tag=$(resolve_latest_version)
  if [[ -n "$tag" ]]; then
    printf '%s' "$tag"
  else
    printf '%s' "$FALLBACK_VERSION"
  fi
}

validate_options() {
  local mode="${1:-install}" ok=1 norm
  if [[ -n "$CTID" ]]; then
    if ! is_uint "$CTID" || (( CTID < 100 || CTID > 999999999 )); then
      msg_err "Ungültige Container-ID: '${CTID}' (100–999999999)"
      ok=0
    fi
  elif [[ "$mode" == "install" ]]; then
    msg_err "Container-ID fehlt."
    ok=0
  fi
  if ! is_uint "$CPU" || (( CPU < 1 || CPU > 64 )); then msg_err "Ungültige CPU-Anzahl: '${CPU}' (1–64)"; ok=0; fi
  if ! is_uint "$RAM" || (( RAM < 512 || RAM > 262144 )); then msg_err "Ungültige RAM-Größe: '${RAM}' MB (512–262144)"; ok=0; fi
  if ! is_uint "$DISK" || (( DISK < 4 || DISK > 512 )); then msg_err "Ungültige Disk-Größe: '${DISK}' GB (4–512)"; ok=0; fi
  if ! is_uint "$SWAP" || (( SWAP > 65536 )); then msg_err "Ungültige Swap-Größe: '${SWAP}' MB (0–65536)"; ok=0; fi
  if [[ "$UNPRIV" != "0" && "$UNPRIV" != "1" ]]; then msg_err "UNPRIV muss 0 oder 1 sein."; ok=0; fi
  if [[ ! "$BRIDGE" =~ ^[A-Za-z0-9_.+-]+$ ]]; then msg_err "Ungültiger Bridge-Name: '${BRIDGE}'"; ok=0; fi
  if [[ -n "$STATIC_IP" ]]; then
    if [[ ! "$STATIC_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] || ! valid_ipv4 "${STATIC_IP%/*}"; then
      msg_err "Ungültige statische IP (CIDR erwartet, z. B. 192.168.1.50/24): '${STATIC_IP}'"
      ok=0
    elif (( 10#${STATIC_IP#*/} < 1 || 10#${STATIC_IP#*/} > 32 )); then
      msg_err "Ungültige Netzmaske in '${STATIC_IP}' (1–32)"
      ok=0
    fi
  elif [[ -n "$GATEWAY" ]]; then
    msg_err "--gateway braucht --static-ip (CIDR)."
    ok=0
  fi
  if [[ -n "$GATEWAY" ]] && ! valid_ipv4 "$GATEWAY"; then msg_err "Ungültiges Gateway: '${GATEWAY}'"; ok=0; fi
  if ! is_uint "$APP_PORT" || (( APP_PORT < 1 || APP_PORT > 65535 )); then msg_err "Ungültiger Web-Port: '${APP_PORT}'"; ok=0; fi
  if ! is_uint "$WORKER_PORT" || (( WORKER_PORT < 1 || WORKER_PORT > 65535 )); then msg_err "Ungültiger Worker-Port: '${WORKER_PORT}'"; ok=0; fi
  if [[ "$APP_PORT" == "$WORKER_PORT" ]]; then msg_err "Web-Port und Worker-Port müssen unterschiedlich sein."; ok=0; fi
  if [[ ! "$ADMIN_EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]; then
    msg_err "Ungültige Admin-E-Mail: '${ADMIN_EMAIL}'"
    ok=0
  fi
  if [[ -n "$APP_PASSWORD" ]] && (( ${#APP_PASSWORD} < 16 )); then
    msg_err "Admin-Passwort muss mindestens 16 Zeichen lang sein (OpenReader-Anforderung)."
    ok=0
  fi
  if [[ -n "$TARGET_VERSION" ]]; then
    norm=$(normalize_version "$TARGET_VERSION")
    if [[ ! "$norm" =~ ^(latest|v[0-9]+\.[0-9]+(\.[0-9]+)?(-[A-Za-z0-9.]+)?)$ ]]; then
      msg_err "Ungültige App-Version: '${TARGET_VERSION}' (z. B. v5.8.1 oder 5.8.1)"
      ok=0
    fi
  fi
  if [[ -n "$STORAGE" && ! "$STORAGE" =~ ^[A-Za-z0-9_.+-]+$ ]]; then msg_err "Ungültiger Storage-Name: '${STORAGE}'"; ok=0; fi
  if [[ -n "$TEMPLATE_STORAGE" && ! "$TEMPLATE_STORAGE" =~ ^[A-Za-z0-9_.+-]+$ ]]; then msg_err "Ungültiger Template-Storage: '${TEMPLATE_STORAGE}'"; ok=0; fi
  (( ok ))
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
}

require_pve() {
  command -v pct >/dev/null 2>&1 || die "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  command -v pvesm >/dev/null 2>&1 || die "pvesm nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  command -v pveam >/dev/null 2>&1 || die "pveam nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
}

setup_logging() {
  local dir
  dir=$(dirname "$LOG_FILE")
  mkdir -p "$dir" 2>/dev/null || true
  exec > >(tee -a "$LOG_FILE") 2>&1
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <Prompt> <Default> <Zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if (( NON_INTERACTIVE )); then
    printf -v "$__var" '%s' "$default"
    return 0
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer || true
  else
    read -erp "${prompt}: " answer || true
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <Prompt> <Default y|n>
  local prompt=$1 default=${2:-n} answer=""
  if (( NON_INTERACTIVE )); then
    [[ "$default" == "y" ]]
    return
  fi
  if [[ "$default" == "y" ]]; then
    read -r -p "${prompt} [J/n]: " answer || true
  else
    read -r -p "${prompt} [j/N]: " answer || true
  fi
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

ask_password() { # <Prompt> <Zielvariable> <MinLaenge>
  local prompt=$1 __var=$2 minlen=${3:-12} p1="" p2=""
  if (( NON_INTERACTIVE )); then
    return 0
  fi
  while true; do
    read -rsp "${prompt} (leer = automatisch generieren): " p1 || true
    echo
    if [[ -z "$p1" ]]; then
      printf -v "$__var" ''
      return 0
    fi
    if (( ${#p1} < minlen )); then
      msg_warn "Mindestens ${minlen} Zeichen."
      continue
    fi
    read -rsp "Passwort wiederholen: " p2 || true
    echo
    if [[ "$p1" == "$p2" ]]; then
      printf -v "$__var" '%s' "$p1"
      return 0
    fi
    msg_warn "Passwörter stimmen nicht überein."
  done
}

interactive_prompts() {
  (( NON_INTERACTIVE )) && return 0
  local input=""
  while true; do
    ask "Container-ID" "$CTID" input
    if ! is_uint "$input" || (( input < 100 || input > 999999999 )); then
      msg_err "Ungültige Container-ID (100–999999999)."
      continue
    fi
    if ct_exists "$input" || qm_exists "$input"; then
      msg_err "ID $input ist bereits belegt."
      continue
    fi
    CTID="$input"
    break
  done
  ask "CPU-Kerne" "$CPU" CPU
  ask "RAM in MB" "$RAM" RAM
  ask "Disk in GB" "$DISK" DISK
  if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
    UNPRIV=1
  else
    UNPRIV=0
    msg_warn "Privileged Container – mehr Host-Angriffsfläche. Nur wenn zwingend nötig."
  fi
  ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
  if [[ -n "$STATIC_IP" ]]; then
    ask "Gateway" "$GATEWAY" GATEWAY
  fi
  ask_password "Root-Passwort für Container ${CTID}" CT_PASSWORD 12
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password 18)
  ask "Admin-E-Mail für ${APP_NAME}" "$ADMIN_EMAIL" ADMIN_EMAIL
  ask_password "Admin-Passwort für ${APP_NAME} (mind. 16 Zeichen)" APP_PASSWORD 16
}

# ── Proxmox-Hilfsfunktionen ─────────────────────────────────────────────────
ct_exists() { pct status "$1" &>/dev/null; }
qm_exists() { qm status "$1" &>/dev/null; }

pct_hostname() {
  pct config "$1" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname:/ { print $2; exit }'
}

find_ct_by_hostname() {
  pct list 2>/dev/null | LC_ALL=C awk -v n="$APP_SLUG" '
    NR > 1 { for (i = 2; i <= NF; i++) if ($i == n) { print $1; exit } }'
}

next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while ct_exists "$id" || qm_exists "$id"; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}

container_running() {
  local st
  st=$(pct status "$CTID" 2>/dev/null) || return 1
  [[ "$st" == *running* ]]
}

get_ct_ip() {
  local id=$1 ip=""
  ip=$(pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null \
    | LC_ALL=C awk '{ print $4 }' | cut -d/ -f1 | head -n1 || true)
  printf '%s' "$ip"
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
pvesm_rows() {
  pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR == 1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4; avail = $(NF - 1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }'
}

select_storage() {
  CURRENT_STAGE="Storage-Wahl"
  local rows name type total avail reserve fits row
  if [[ -n "$STORAGE" ]]; then
    rows=$(pvesm_rows)
    row=$(printf '%s\n' "$rows" | LC_ALL=C awk -v n="$STORAGE" '$1 == n { print; exit }')
    [[ -n "$row" ]] || {
      msg_err "Storage '${STORAGE}' existiert nicht, ist inaktiv oder unterstützt kein rootdir."
      exit 1
    }
    read -r name type total avail <<< "$row"
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
    (( fits )) || {
      msg_err "Storage '${name}' hat nur ${avail} GB frei, ${DISK} GB sind nötig."
      exit 1
    }
    reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
    fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
    if (( ! fits )); then
      msg_warn "Storage '${name}' explizit vorgegeben – Reserve-Regel (${reserve} GB) nicht erfüllt: nach ${DISK} GB bleiben nur $(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { printf "%.1f", a - d }') GB frei."
    fi
    msg_info "Storage explizit gewählt: ${STORAGE} (${avail} GB frei)"
    return 0
  fi

  rows=$(pvesm_rows)
  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  while IFS= read -r row; do
    [[ -n "$row" ]] || continue
    read -r name type total avail <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        reserve=$(LC_ALL=C awk -v t="$total" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" -v r="$reserve" 'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        if (( fits )) && [[ -z "$thin_pick" ]]; then
          thin_pick="$name"; thin_pick_avail="$avail"
        fi
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        if (( fits )) && [[ -z "$other_pick" ]]; then
          other_pick="$name"; other_pick_avail="$avail"
        fi
        ;;
    esac
  done <<< "$rows"

  if [[ -n "$thin_pick" ]]; then
    STORAGE="$thin_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder --storage explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

  local arch series tpl=""
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  for series in 13 12; do
    tpl=$(pveam available --section system 2>/dev/null \
      | LC_ALL=C awk -v p="^debian-${series}-standard_" -v a="_${arch}.tar" \
          '$2 ~ p && index($2, a) { print $2 }' \
      | sort -V | tail -n1)
    [[ -n "$tpl" ]] && break
  done
  [[ -n "$tpl" ]] || die "Kein Debian-Template (13 oder 12, ${arch}) verfügbar."

  local tpl_storage="${TEMPLATE_STORAGE:-local}"
  msg_info "Lade Template ${tpl} nach ${tpl_storage}"
  pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
    {
      line = $0
      sub(/^.*\//, "", line)
      sub(/[[:space:]].*$/, "", line)
      if (line == b) { print $1; exit }
    }') || true
  if [[ -z "$TEMPLATE_VOLID" ]]; then
    TEMPLATE_VOLID=$(pveam list 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
      {
        line = $0
        sub(/^.*\//, "", line)
        sub(/[[:space:]].*$/, "", line)
        if (line == b) { print $1; exit }
      }') || true
  fi
  [[ -n "$TEMPLATE_VOLID" ]] || die "Template ${tpl} wurde nicht gefunden (pveam list ${tpl_storage})."
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP}"
    [[ -n "$GATEWAY" ]] && net+=",gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$APP_SLUG"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --description "${APP_SLUG} - ${REPO_URL}"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  # PVE 9 setzt onboot nicht zuverlässig aus --onboot → explizit setzen und prüfen.
  pct set "$CTID" --onboot 1 >/dev/null
  msg_ok "Container ${CTID} erstellt und gestartet"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for ((i = 1; i <= 60; i++)); do
    container_running && break
    sleep 1
  done
  container_running || die "Container ${CTID} läuft nach 60 s nicht."

  for ((i = 1; i <= 90; i++)); do
    CT_IP=$(get_ct_ip "$CTID")
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  if [[ -z "$CT_IP" ]]; then
    msg_err "Container ${CTID} hat keine IPv4-Adresse erhalten."
    pct exec "$CTID" -- ip addr || true
    exit 1
  fi
  msg_ok "Container-IP: ${CT_IP}"
}

# Führt ein Skript (von stdin) im Container aus; Argumente als $1…$n.
ct_run() {
  local script
  script=$(cat)
  pct exec "$CTID" -- bash -c "$script" -- "$@"
}

write_ct_file() { # $1 = Zielpfad im CT, Inhalt via stdin
  pct exec "$CTID" -- tee "$1" >/dev/null
}

# ── .env-Helfer ─────────────────────────────────────────────────────────────
env_get() { # $1 = Schlüssel, liest $ENV_CONTENT
  printf '%s\n' "$ENV_CONTENT" | LC_ALL=C awk -F= -v k="$1" '
    $1 == k { sub(/^[^=]*=/, ""); print; exit }'
}

env_set() { # $1 = Schlüssel, $2 = Wert (überschreibt oder hängt an)
  local key=$1 val=$2
  ENV_CONTENT=$(printf '%s\n' "$ENV_CONTENT" | LC_ALL=C awk -v k="$key" -v v="$val" '
    BEGIN { FS = "=" }
    $1 == k { print k "=" v; found = 1; next }
    { print }
    END { if (!found) print k "=" v }')
}

env_hash() {
  printf '%s\n' "$ENV_CONTENT" | grep -v '^OPENREADER_VERSION=' | sha256sum | cut -d' ' -f1
}

build_fresh_env() {
  local auth_secret
  auth_secret=$(gen_password 32)
  ENV_CONTENT="# OpenReader – Proxmox-LXC-Konfiguration (vom Installer erzeugt, chmod 600).
# AUTH_SECRET verschlüsselt gespeicherte Provider-Keys – niemals ändern!
OPENREADER_VERSION=${TARGET_VERSION}
APP_PORT=${APP_PORT}
WORKER_PORT=${WORKER_PORT}
BASE_URL=http://${CT_IP}:${APP_PORT}
AUTH_TRUSTED_ORIGINS=http://${CT_IP}:${APP_PORT},http://${APP_SLUG}:${APP_PORT}
AUTH_SECRET=${auth_secret}
BOOTSTRAP_ADMIN_EMAIL=${ADMIN_EMAIL}
BOOTSTRAP_ADMIN_PASSWORD=${APP_PASSWORD}
COMPUTE_WORKER_PUBLIC_URL=http://${CT_IP}:${WORKER_PORT}
ONNX_NUM_THREADS=${ONNX_THREADS}"
}

build_compose() {
  cat <<COMPOSE
# OpenReader – Slim-Stack für Proxmox LXC (OpenReader + Kokoro-FastAPI CPU).
# Vorlage: examples/docker/compose.yml des Upstream-Projekts (MIT),
# angepasst: gepinnte Images, Bind-Mount ./data, nur UI- und Worker-Port,
# Kokoro ohne Host-Port (nur im Compose-Netz erreichbar).
name: openreader

services:
  openreader:
    image: ghcr.io/richardr1126/openreader:\${OPENREADER_VERSION}
    container_name: openreader
    restart: unless-stopped
    depends_on:
      kokoro-tts:
        condition: service_started
    environment:
      BASE_URL: \${BASE_URL}
      AUTH_SECRET: \${AUTH_SECRET}
      AUTH_TRUSTED_ORIGINS: \${AUTH_TRUSTED_ORIGINS}
      BOOTSTRAP_ADMIN_EMAIL: \${BOOTSTRAP_ADMIN_EMAIL}
      BOOTSTRAP_ADMIN_PASSWORD: \${BOOTSTRAP_ADMIN_PASSWORD}
      USE_ANONYMOUS_AUTH_SESSIONS: "false"
      COMPUTE_WORKER_HOST: 0.0.0.0
      COMPUTE_WORKER_PUBLIC_URL: \${COMPUTE_WORKER_PUBLIC_URL}
      COMPUTE_TTS_PLAYBACK_SEGMENT_TIMEOUT_MS: "180000"
      RUNTIME_SEED_JSON: |-
        {
          "version": 1,
          "runtimeConfig": {
            "defaultTtsProvider": "kokoro",
            "signupPolicy": "closed"
          },
          "providers": [
            {
              "slug": "kokoro",
              "displayName": "Kokoro",
              "providerType": "custom-openai",
              "baseUrl": "http://kokoro-tts:8880/v1",
              "defaultModel": "kokoro",
              "enabled": true
            }
          ]
        }
    ports:
      - "\${APP_PORT}:3003"
      - "\${WORKER_PORT}:8081"
    volumes:
      - ./data:/app/docstore

  kokoro-tts:
    image: ${KOKORO_IMAGE}
    container_name: openreader-kokoro
    restart: unless-stopped
    environment:
      ONNX_NUM_THREADS: "\${ONNX_NUM_THREADS:-4}"
      ONNX_INTER_OP_THREADS: "2"
      ONNX_EXECUTION_MODE: parallel
      ONNX_OPTIMIZATION_LEVEL: all
      ONNX_MEMORY_PATTERN: "true"
      ONNX_ARENA_EXTEND_STRATEGY: kNextPowerOfTwo
COMPOSE
}

# ── In-Container-Setup ──────────────────────────────────────────────────────
install_docker_inner() {
  CURRENT_STAGE="Docker-Installation"
  ct_run "$APP_DIR" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
APP_DIR_IN="$1"

apt_retry() {
  local n
  for n in 1 2 3 4 5; do
    if apt-get -o Acquire::Retries=3 "$@"; then return 0; fi
    echo "apt-get $* fehlgeschlagen (Versuch ${n}/5, evtl. apt-Lock) – warte 10 s" >&2
    sleep 10
  done
  return 1
}

echo ">>> Paketliste aktualisieren"
apt_retry update -qq
apt_retry install -y -qq ca-certificates curl gnupg openssl
apt-get check >/dev/null

timedatectl set-timezone Europe/Berlin >/dev/null 2>&1 || true

if ! command -v docker >/dev/null 2>&1; then
  echo ">>> Docker CE aus dem offiziellen Debian-Repo installieren"
  install -m 0755 -d /etc/apt/keyrings
  mkdir -p /etc/apt/sources.list.d
  curl -fsSL --retry 3 --retry-delay 2 https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  arch="$(dpkg --print-architecture)"
  # shellcheck disable=SC1091
  . /etc/os-release
  codename="${VERSION_CODENAME:-trixie}"
  echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian ${codename} stable" > /etc/apt/sources.list.d/docker.list
  apt_retry update -qq
  apt_retry install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
else
  echo ">>> Docker bereits vorhanden: $(docker --version 2>/dev/null || echo unbekannt)"
fi
apt-get clean >/dev/null 2>&1 || true
rm -rf /var/lib/apt/lists/* 2>/dev/null || true

dpkg -s docker-ce >/dev/null 2>&1 || { echo "docker-ce ist nach der Installation nicht registriert." >&2; exit 1; }
apt-get check >/dev/null
command -v docker >/dev/null 2>&1 || { echo "docker-Binary fehlt nach der Installation." >&2; exit 1; }
docker compose version >/dev/null 2>&1 || { echo "docker compose Plugin fehlt." >&2; exit 1; }

echo ">>> Docker-Daemon aktivieren/starten"
systemctl enable docker >/dev/null 2>&1 || true
systemctl start docker >/dev/null 2>&1 || true
ok=0
for i in $(seq 1 30); do
  if docker info >/dev/null 2>&1; then ok=1; break; fi
  sleep 2
done
[ "$ok" -eq 1 ] || { echo "Docker-Daemon antwortet nicht (systemctl status docker / journalctl -u docker)." >&2; exit 1; }

mkdir -p "$APP_DIR_IN"
echo ">>> Docker bereit: $(docker --version 2>/dev/null), $(docker compose version 2>/dev/null)"
SCRIPT
}

compose_pull_inner() {
  CURRENT_STAGE="Images ziehen"
  ct_run "$APP_DIR" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
APP_DIR_IN="$1"
cd "$APP_DIR_IN"
echo ">>> Compose-Datei prüfen (docker compose config -q)"
docker compose config -q || { echo "docker compose config meldet Fehler (docker-compose.yml/.env prüfen)." >&2; exit 1; }
echo ">>> Images ziehen (OpenReader + Kokoro-FastAPI, kann einige Minuten dauern)"
pulled=0
for n in 1 2 3; do
  if docker compose pull; then pulled=1; break; fi
  echo "docker compose pull fehlgeschlagen (Versuch ${n}/3) – warte 10 s" >&2
  sleep 10
done
[ "$pulled" -eq 1 ] || { echo "docker compose pull fehlgeschlagen – Images nicht erreichbar (GHCR)." >&2; exit 1; }
avail_kb=$(df -Pk / 2>/dev/null | awk 'NR == 2 { print $4 }')
if [ "${avail_kb:-0}" -lt 2097152 ]; then
  echo ">>> WARNUNG: nur $(( ${avail_kb:-0} / 1024 )) MB frei auf / – die Images brauchen ~11 GB, Modelle/Dokumente kommen dazu." >&2
  echo "    Empfehlung: mit --disk 20 neu anlegen oder im CT vergrößern (pct resize <ID> rootfs +8G)." >&2
fi
echo ">>> Images bereit"
SCRIPT
}

setup_systemd_inner() {
  CURRENT_STAGE="systemd-Unit"
  ct_run "$APP_DIR" <<'SCRIPT'
set -Eeuo pipefail
export PATH="${PATH}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
APP_DIR_IN="$1"
mkdir -p /etc/systemd/system
cat > /etc/systemd/system/openreader.service <<UNIT
[Unit]
Description=OpenReader (Docker Compose)
After=network-online.target docker.service
Wants=network-online.target
Requires=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${APP_DIR_IN}
ExecStart=/usr/bin/docker compose up -d --remove-orphans
ExecStop=-/usr/bin/docker compose down
TimeoutStartSec=900

[Install]
WantedBy=multi-user.target
UNIT
chmod 644 /etc/systemd/system/openreader.service
systemctl daemon-reload
systemctl enable openreader >/dev/null 2>&1 || true
systemctl restart openreader
SCRIPT
}

# ── Verifikation ────────────────────────────────────────────────────────────
verify() {
  local do_login="${1:-0}"
  CURRENT_STAGE="Verifikation"
  local i ok=1 active=0 http_ok=0 manifest_ok=0 worker_ok=0 login_ok=0
  local code="000" mcode="000" wcode="000" lcode="000" mbody="" lbody=""

  for ((i = 1; i <= 45; i++)); do
    if pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
      active=1
      break
    fi
    sleep 2
  done
  if (( active )); then
    msg_ok "Service ${SERVICE_NAME} ist aktiv"
  else
    msg_err "Service ${SERVICE_NAME} ist NICHT aktiv"
    ok=0
  fi

  for ((i = 1; i <= 450; i++)); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${CT_IP}:${APP_PORT}/" 2>/dev/null || true)
    case "$code" in
      200|301|302|307|308) http_ok=1; break ;;
    esac
    sleep 2
  done
  if (( http_ok )); then
    msg_ok "Web-UI antwortet: http://${CT_IP}:${APP_PORT}/ → HTTP ${code}"
  else
    msg_err "Web-UI antwortet nach 900 s nicht auf Port ${APP_PORT} (letzter HTTP-Code: ${code:-000})."
    ok=0
  fi

  if (( http_ok )); then
    for ((i = 1; i <= 10; i++)); do
      mcode=$(curl -s -o "$TMP_DIR/manifest.json" -w '%{http_code}' --max-time 10 \
        "http://${CT_IP}:${APP_PORT}/manifest.json" 2>/dev/null || true)
      if [[ "$mcode" == "200" ]]; then
        mbody=$(cat "$TMP_DIR/manifest.json" 2>/dev/null || true)
        if [[ "$mbody" == *'"OpenReader"'* ]]; then manifest_ok=1; break; fi
      fi
      sleep 1
    done
    if (( manifest_ok )); then
      msg_ok "PWA-Manifest erreichbar: /manifest.json → HTTP 200 (OpenReader)"
    else
      msg_warn "PWA-Manifest /manifest.json nicht wie erwartet (HTTP ${mcode:-000})."
    fi
  fi

  for ((i = 1; i <= 150; i++)); do
    wcode=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
      "http://${CT_IP}:${WORKER_PORT}/health/live" 2>/dev/null || true)
    [[ "$wcode" == "200" ]] && { worker_ok=1; break; }
    sleep 2
  done
  if (( worker_ok )); then
    msg_ok "Compute-Worker antwortet: http://${CT_IP}:${WORKER_PORT}/health/live → HTTP 200"
  else
    msg_err "Compute-Worker antwortet nach 300 s nicht auf Port ${WORKER_PORT} (letzter HTTP-Code: ${wcode:-000})."
    ok=0
  fi

  if (( do_login )) && (( http_ok )); then
    for ((i = 1; i <= 20; i++)); do
      lcode=$(printf '{"email":"%s","password":"%s"}' "$ADMIN_EMAIL" "$APP_PASSWORD" \
        | curl -s -o "$TMP_DIR/login.json" -w '%{http_code}' --max-time 15 -X POST \
            -H 'Content-Type: application/json' \
            -H "Origin: http://${CT_IP}:${APP_PORT}" \
            --data-binary @- \
            "http://${CT_IP}:${APP_PORT}/api/auth/sign-in/email" 2>/dev/null || true)
      lbody=$(cat "$TMP_DIR/login.json" 2>/dev/null || true)
      if [[ "$lcode" == "200" && "$lbody" == *'"user"'* ]]; then
        login_ok=1
        break
      fi
      sleep 2
    done
    if (( login_ok )); then
      msg_ok "Login-Check (${ADMIN_EMAIL}) → HTTP 200"
    else
      msg_err "Login-Check mit Initial-Passwort fehlgeschlagen (HTTP ${lcode:-000}) – Bootstrap-Admin/Passwort prüfen."
      ok=0
    fi
  fi

  if (( ! ok )); then
    msg_info "---- Diagnose ----"
    pct exec "$CTID" -- systemctl status "$SERVICE_NAME" --no-pager -l || true
    pct exec "$CTID" -- bash -c "cd '${APP_DIR}' 2>/dev/null && docker compose ps -a && docker compose logs --tail 80" || true
    pct exec "$CTID" -- bash -c 'ss -ltnp 2>/dev/null || true' || true
    msg_err "Installation unvollständig – siehe Ausgabe oben."
    exit 1
  fi
}

# ── Summary ─────────────────────────────────────────────────────────────────
summary() {
  local cfg cores mem rootfs size st ver="unbekannt" email="" init_pw="" env_raw=""
  cfg=$(pct config "$CTID" 2>/dev/null || true)
  cores=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^cores:/ { print $2; exit }')
  mem=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^memory:/ { print $2; exit }')
  rootfs=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^rootfs:/ { print $2; exit }')
  size=$(printf '%s' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
  st=${rootfs%%:*}
  env_raw=$(pct exec "$CTID" -- cat "$APP_DIR/.env" 2>/dev/null || true)
  if [[ -n "$env_raw" ]]; then
    ENV_CONTENT="$env_raw"
    ver=$(env_get OPENREADER_VERSION); [[ -n "$ver" ]] || ver="unbekannt"
    email=$(env_get BOOTSTRAP_ADMIN_EMAIL)
    init_pw=$(env_get BOOTSTRAP_ADMIN_PASSWORD)
  fi
  [[ -n "$email" ]] || email="$ADMIN_EMAIL"
  [[ -n "$init_pw" ]] || init_pw="$APP_PASSWORD"

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  URL         : %shttp://%s:%s/%s\n' "$GN" "$CT_IP" "$APP_PORT" "$CL"
  printf '  Worker-Port : http://%s:%s (Playback-Audio – muss vom Browser erreichbar sein)\n' "$CT_IP" "$WORKER_PORT"
  printf '  Anmeldung   : E-Mail %s%s%s / Initial-Passwort %s%s%s\n' "$GN" "$email" "$CL" "$GN" "$init_pw" "$CL"
  printf '                Nach dem ersten Login unter Settings → Account ändern;\n'
  printf '                erst danach erscheint der Admin-Tab (Upstream-Verhalten).\n'
  printf '  Version     : %s (ghcr.io/richardr1126/openreader:%s + %s)\n' "$ver" "$ver" "$KOKORO_IMAGE"
  printf '  Upstream    : %s (MIT)\n' "$UPSTREAM_URL"
  printf '  Hostname    : %s\n' "$APP_SLUG"
  printf '  CTID        : %s\n' "$CTID"
  printf '  Ressourcen  : %s vCPU, %s MB RAM, %s Disk' "${cores:-$CPU}" "${mem:-$RAM}" "${size:-${DISK}G}"
  [[ -n "$st" ]] && printf ' (%s)' "$st"
  printf '\n'
  printf '  Daten       : %s (Bind-Mount im CT)\n' "$DATA_DIR"
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-PW     : %s (wird im Klartext angezeigt – danach ändern!)\n' "$CT_PASSWORD"
  fi
  printf '  Update      : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --update --id %s\n' "$RAW_URL" "$CTID"
  printf '  Status      : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --status --id %s\n' "$RAW_URL" "$CTID"
  printf '  Entfernen   : bash -c "$(wget --no-cache --no-cookies -qLO - %s)" -- --uninstall --id %s --yes\n' "$RAW_URL" "$CTID"
  printf '  Konsole     : pct enter %s\n' "$CTID"
  printf '\n'
  printf '%sHinweis:%s Registrierung ist standardmäßig geschlossen (nur der Admin existiert).\n' "$YW" "$CL"
  printf '  Weitere Konten freigeben: Settings → Admin → Access (Open/Approve).\n'
  printf '  TTS: Kokoro-FastAPI (CPU) ist als Standard-Provider eingerichtet; weitere Provider\n'
  printf '  (OpenAI, OpenRouter, …) unter Settings → Admin → Shared providers.\n'
}

# ── Update ──────────────────────────────────────────────────────────────────
resolve_existing_ctid() {
  if [[ -n "$CTID" ]]; then
    is_uint "$CTID" || die "Ungültige Container-ID: '${CTID}'"
    return 0
  fi
  local id
  id=$(find_ct_by_hostname)
  if [[ -n "$id" ]]; then
    CTID="$id"
    msg_info "Container ${CTID} (${APP_SLUG}) automatisch gefunden"
    return 0
  fi
  if (( NON_INTERACTIVE )); then
    die "Kein Container für '${APP_SLUG}' gefunden – --id <CTID> setzen."
  fi
  local input=""
  read -r -p "Container-ID der bestehenden Installation: " input || true
  if ! is_uint "$input"; then
    die "Keine gültige Container-ID angegeben."
  fi
  CTID="$input"
}

refresh_urls_if_ip_changed() {
  local changed=0 cur base wurl
  cur=$(env_get BASE_URL)
  if [[ "$cur" =~ ^http://([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+)$ ]]; then
    if [[ "${BASH_REMATCH[1]}" != "$CT_IP" ]]; then
      base="http://${CT_IP}:${BASH_REMATCH[2]}"
      env_set BASE_URL "$base"
      changed=1
    fi
  fi
  wurl=$(env_get COMPUTE_WORKER_PUBLIC_URL)
  if [[ "$wurl" =~ ^http://([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+):([0-9]+)$ ]]; then
    if [[ "${BASH_REMATCH[1]}" != "$CT_IP" ]]; then
      env_set COMPUTE_WORKER_PUBLIC_URL "http://${CT_IP}:${BASH_REMATCH[2]}"
      changed=1
    fi
  fi
  if (( changed )); then
    env_set AUTH_TRUSTED_ORIGINS "http://${CT_IP}:${APP_PORT},http://${APP_SLUG}:${APP_PORT}"
    msg_warn "CT-IP hat sich geändert – BASE_URL und COMPUTE_WORKER_PUBLIC_URL auf ${CT_IP} angepasst."
  fi
  return 0
}

update_script() {
  CURRENT_STAGE="Update"
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if ! container_running; then
    msg_info "Starte gestoppten Container ${CTID}"
    pct start "$CTID"
  fi
  wait_for_container

  local env_raw
  env_raw=$(pct exec "$CTID" -- cat "$APP_DIR/.env" 2>/dev/null || true)
  [[ -n "$env_raw" ]] || die "Keine OpenReader-Installation in CT ${CTID} (${APP_DIR}/.env fehlt)."
  ENV_CONTENT="$env_raw"

  local cur_ver new_ver
  cur_ver=$(env_get OPENREADER_VERSION); [[ -n "$cur_ver" ]] || cur_ver="unbekannt"
  APP_PORT=$(env_get APP_PORT); APP_PORT="${APP_PORT:-3003}"
  WORKER_PORT=$(env_get WORKER_PORT); WORKER_PORT="${WORKER_PORT:-8081}"
  ADMIN_EMAIL=$(env_get BOOTSTRAP_ADMIN_EMAIL); [[ -n "$ADMIN_EMAIL" ]] || ADMIN_EMAIL="admin@openreader.local"
  APP_PASSWORD=$(env_get BOOTSTRAP_ADMIN_PASSWORD)
  ONNX_THREADS=$(env_get ONNX_NUM_THREADS); [[ -n "$ONNX_THREADS" ]] || ONNX_THREADS="${CPU:-4}"

  if [[ -n "$TARGET_VERSION" ]]; then
    new_ver=$(normalize_version "$TARGET_VERSION")
  else
    new_ver=$(resolve_latest_version)
    if [[ -z "$new_ver" ]]; then
      new_ver="$cur_ver"
      msg_warn "Release-API nicht erreichbar – behalte Version ${cur_ver}."
    fi
  fi
  [[ -n "$new_ver" ]] || new_ver="$cur_ver"
  msg_info "Version: ${cur_ver} → ${new_ver}"

  ENV_HASH_BEFORE=$(env_hash)
  refresh_urls_if_ip_changed

  # Backup der alten Dateien
  pct exec "$CTID" -- cp -p "$APP_DIR/docker-compose.yml" "$APP_DIR/docker-compose.yml.bak" 2>/dev/null || true
  pct exec "$CTID" -- cp -p "$APP_DIR/.env" "$APP_DIR/.env.bak" 2>/dev/null || true

  env_set OPENREADER_VERSION "$new_ver"
  local hash_after
  hash_after=$(env_hash)

  pct exec "$CTID" -- mkdir -p "$APP_DIR" "$DATA_DIR"
  build_compose | pct exec "$CTID" -- tee "$APP_DIR/docker-compose.yml" >/dev/null
  write_ct_file "$APP_DIR/.env" <<< "$ENV_CONTENT"
  pct exec "$CTID" -- chmod 600 "$APP_DIR/.env"

  if [[ "$ENV_HASH_BEFORE" == "$hash_after" ]]; then
    msg_ok "Konfiguration erhalten (Hash unverändert: ${hash_after:0:12}…)"
  else
    msg_warn "Konfiguration angepasst (CT-IP/URLs) – Secrets, Provider-Keys und Daten bleiben erhalten."
  fi

  compose_pull_inner
  setup_systemd_inner
  verify 0
  TARGET_VERSION="$new_ver"
  summary
  msg_ok "Update abgeschlossen."
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  local state="stopped" svc="inactive" ip="" code="000" wcode="000" ver="unbekannt" env_raw=""
  container_running && state="running"
  if [[ "$state" == "running" ]]; then
    pct exec "$CTID" -- systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null && svc="active" || true
    ip=$(get_ct_ip "$CTID")
    env_raw=$(pct exec "$CTID" -- cat "$APP_DIR/.env" 2>/dev/null || true)
    if [[ -n "$env_raw" ]]; then
      ENV_CONTENT="$env_raw"
      APP_PORT=$(env_get APP_PORT); APP_PORT="${APP_PORT:-3003}"
      WORKER_PORT=$(env_get WORKER_PORT); WORKER_PORT="${WORKER_PORT:-8081}"
      ver=$(env_get OPENREADER_VERSION); [[ -n "$ver" ]] || ver="unbekannt"
    fi
    if [[ -n "$ip" ]]; then
      code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${ip}:${APP_PORT}/" 2>/dev/null || true)
      [[ -n "$code" ]] || code="000"
      wcode=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://${ip}:${WORKER_PORT}/health/live" 2>/dev/null || true)
      [[ -n "$wcode" ]] || wcode="000"
    fi
  fi
  printf '  Container : %s (%s)\n' "$CTID" "$APP_SLUG"
  printf '  Zustand   : %s\n' "$state"
  printf '  Service   : %s (%s)\n' "$svc" "$SERVICE_NAME"
  printf '  IP        : %s\n' "${ip:-<keine>}"
  printf '  HTTP      : %s → http://%s:%s/\n' "$code" "${ip:-<ip>}" "$APP_PORT"
  printf '  Worker    : %s → http://%s:%s/health/live\n' "$wcode" "${ip:-<ip>}" "$WORKER_PORT"
  printf '  Version   : %s\n' "$ver"
  [[ "$state" == "running" && "$svc" == "active" && "$code" == "200" ]] || exit 1
}

# ── Uninstall ───────────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Uninstall"
  resolve_existing_ctid
  ct_exists "$CTID" || die "Container ${CTID} existiert nicht."
  if (( ! ASSUME_YES )); then
    if (( NON_INTERACTIVE )); then
      die "Uninstall im non-interactive Modus benötigt --yes."
    fi
    local answer=""
    read -r -p "Container ${CTID} (${APP_NAME}) inkl. aller Dokumente/Audio-Daten wirklich löschen? [j/N]: " answer || true
    [[ "$answer" =~ ^[jJyY]$ ]] || { msg_info "Abgebrochen."; exit 0; }
  fi
  if container_running; then
    pct stop "$CTID" || true
  fi
  pct destroy "$CTID" --purge
  msg_ok "Container ${CTID} (${APP_NAME}) entfernt."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  require_root
  require_pve
  setup_logging
  if (( DEBUG )); then set -x; fi
  TMP_DIR=$(mktemp -d)
  trap cleanup EXIT
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  apply_runtime_defaults
  msg_info "${APP_NAME}-Installer ${INSTALLER_VERSION} (Log: ${LOG_FILE})"

  case "$ACTION" in
    status)
      resolve_existing_ctid
      validate_options update || exit 1
      status_script
      exit 0
      ;;
    uninstall)
      resolve_existing_ctid
      validate_options update || exit 1
      uninstall_script
      exit 0
      ;;
    update)
      resolve_existing_ctid
      validate_options update || exit 1
      update_script
      exit 0
      ;;
  esac

  # Installations-Pfad: bestehenden eigenen CT finden oder neue ID wählen.
  if [[ -n "$CTID" ]]; then
    validate_options install || exit 1
    if ct_exists "$CTID" || qm_exists "$CTID"; then
      if ! ct_exists "$CTID" || [[ "$(pct_hostname "$CTID")" != "$APP_SLUG" ]]; then
        die "ID ${CTID} ist bereits belegt (CT/VM) – bitte andere --id wählen."
      fi
    fi
  else
    local existing
    existing=$(find_ct_by_hostname)
    if [[ -n "$existing" ]]; then
      CTID="$existing"
      msg_info "Bestehende Installations-Container ${CTID} (${APP_SLUG}) gefunden"
    else
      CTID=$(next_free_id)
      validate_options install || exit 1
    fi
  fi

  if ct_exists "$CTID"; then
    if (( FORCE )); then
      if (( NON_INTERACTIVE && ! ASSUME_YES )); then
        die "--force im non-interactive Modus benötigt --yes."
      fi
      if (( ! ASSUME_YES )); then
        ask_yes_no "Container ${CTID} inkl. Daten löschen und neu installieren?" n || { msg_info "Abgebrochen."; exit 0; }
      fi
      local forced_id="$CTID"
      if container_running; then
        pct stop "$CTID" 2>/dev/null || true
      fi
      pct destroy "$CTID" --purge
      msg_ok "Alter Container ${forced_id} entfernt – Neuinstallation folgt."
      CTID="$forced_id"
    else
      msg_warn "Container ${CTID} existiert bereits."
      if (( NON_INTERACTIVE )) || ask_yes_no "Update von ${APP_NAME} in ${CTID} durchführen?" y; then
        validate_options update || exit 1
        update_script
        exit 0
      fi
      msg_info "Kein Update gewünscht – beende."
      exit 0
    fi
  fi

  interactive_prompts
  validate_options install || exit 1
  if [[ -z "$CT_PASSWORD" ]]; then
    CT_PASSWORD=$(gen_password 18)
  fi
  if [[ -z "$APP_PASSWORD" ]]; then
    APP_PASSWORD=$(gen_password 16)
    msg_info "Kein Admin-Passwort vorgegeben – 32-stelliges Zufallspasswort generiert (wird in der Zusammenfassung angezeigt)."
  fi

  TARGET_VERSION=$(resolve_target_version)
  [[ -n "$TARGET_VERSION" ]] || TARGET_VERSION="$FALLBACK_VERSION"
  msg_info "App-Version: ${TARGET_VERSION}"
  ONNX_THREADS="$CPU"
  if (( ONNX_THREADS > 8 )); then ONNX_THREADS=8; fi

  if (( DISK < 16 )); then
    msg_warn "Disk ${DISK} GB ist sehr knapp: Die Docker-Images belegen allein ~10,4 GB; empfohlen sind 20 GB (minimum 16 GB)."
  fi
  select_storage
  select_template
  create_container
  wait_for_container
  install_docker_inner

  msg_info "Schreibe docker-compose.yml und .env nach ${APP_DIR}"
  pct exec "$CTID" -- mkdir -p "$APP_DIR" "$DATA_DIR"
  build_compose | pct exec "$CTID" -- tee "$APP_DIR/docker-compose.yml" >/dev/null
  build_fresh_env
  write_ct_file "$APP_DIR/.env" <<< "$ENV_CONTENT"
  pct exec "$CTID" -- chmod 600 "$APP_DIR/.env"

  compose_pull_inner
  setup_systemd_inner
  verify 1
  summary
}

main "$@"
