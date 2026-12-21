#!/usr/bin/env bash
# =============================================================================
#  TYPO3 CMS – Proxmox VE One-Liner Installer (Community-Scripts-Stil)
#  Upstream: https://github.com/TYPO3/typo3  (GPL-2.0-or-later)
#  Repo:     https://github.com/HatchetMan111/Typo3-Proxmox
#
#  Erstellt einen unprivilegierten LXC-Container und installiert darin
#  TYPO3 CMS v14 LTS (Composer-Base-Distribution) mit Apache 2 + PHP-FPM/
#  mod_php, MariaDB und ImageMagick. Das nicht-interaktive TYPO3-Setup legt
#  Datenbank, Admin-Benutzer (System-Maintainer) und eine Basis-Site an.
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)"
#
#  Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 150 --port 8080 --admin-password MeinPasswort1
#
#  Update / Status / Deinstall / Debug:
#    ... " --update [--id 150] | --status [--id 150] | --uninstall --id 150 | --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen („…“) sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
APP_TITLE="TYPO3 CMS"
UPSTREAM_REPO_URL="https://github.com/TYPO3/typo3"
TYPO3_CONSTRAINT_DEFAULT="^14.3"     # v14 LTS (base-distribution ^14.3 → cms-* 14.3.x)
REPO_OWNER="HatchetMan111"
REPO_NAME="Typo3-Proxmox"
REPO_REF="main"
ONE_LINER="bash -c \"\$(wget -qLO - https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_REF}/install/typo3.sh)\""

CT_ID="${TYPO3_CT_ID:-${CTID:-}}"
CT_HOSTNAME="${TYPO3_HOSTNAME:-typo3}"
CT_STORAGE="${TYPO3_STORAGE:-${STORAGE:-}}"
CT_DISK="${TYPO3_DISK:-${DISK:-10}}"
CT_CORES="${TYPO3_CORES:-${CPU:-2}}"
CT_MEMORY="${TYPO3_MEMORY:-${RAM:-2048}}"
CT_SWAP="${TYPO3_SWAP:-1024}"
CT_BRIDGE="${TYPO3_BRIDGE:-vmbr0}"
CT_IP="${TYPO3_IP:-${STATIC_IP:-dhcp}}"
CT_GATEWAY="${TYPO3_GATEWAY:-${GATEWAY:-}}"
CT_PASSWORD="${TYPO3_ROOT_PASSWORD:-${CT_PASSWORD:-}}"
PORT="${TYPO3_PORT:-8080}"
PORT_GIVEN=false
[[ -n "${TYPO3_PORT:-}" ]] && PORT_GIVEN=true
ADMIN_USER="${TYPO3_ADMIN_USER:-admin}"
ADMIN_PASSWORD="${TYPO3_ADMIN_PASSWORD:-}"
ADMIN_EMAIL="${TYPO3_ADMIN_EMAIL:-admin@typo3.local}"
PROJECT_NAME="${TYPO3_PROJECT_NAME:-TYPO3}"
DB_NAME="${TYPO3_DB_NAME:-typo3}"
DB_USER="${TYPO3_DB_USER:-typo3}"
DB_PASSWORD="${TYPO3_DB_PASSWORD:-}"
SITE_URL="${TYPO3_SITE_URL:-}"
TYPO3_CONSTRAINT="${TYPO3_VERSION:-$TYPO3_CONSTRAINT_DEFAULT}"

MODE="install"                       # install | update | status | uninstall
ASSUME_YES=false
FORCE=false
CURRENT_STAGE="Initialisierung"
TEMPLATE_VOLID=""
CT_IP_ADDR=""
TMP_DIR=""

# ── Farben & Logging ───────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  BLUE=$'\033[0;34m'; CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; CYAN=""; BOLD=""; NC=""
fi
info()  { echo -e "${BLUE}ℹ${NC}  $*"; }
ok()    { echo -e "${GREEN}✔${NC}  $*"; }
warn()  { echo -e "${YELLOW}⚠${NC}  $*"; }
err()   { echo -e "${RED}✘${NC}  $*" >&2; }
die()   { err "$*"; exit 1; }
header(){ echo -e "\n${CYAN}${BOLD}━━━ $* ━━━${NC}"; }

cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR" || true
  fi
}
trap cleanup EXIT

# Vollständige Fehlerkette statt nur der letzten Zeile.
on_error() {
  local ec=$1 line=$2 cmd=$3
  set +e
  {
    echo
    echo -e "${RED}${BOLD}████████  INSTALLATION FEHLGESCHLAGEN  ████████${NC}"
    echo "Exit-Code : ${ec}"
    echo "Zeile     : ${line}"
    echo "Befehl    : ${cmd}"
    echo "Phase     : ${CURRENT_STAGE}"
    echo "Modus     : ${MODE}"
    echo "CTID      : ${CT_ID:-<noch nicht gesetzt>}"
    echo "───────────────────────────────────────────────"
    if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" &>/dev/null; then
      echo "--- systemctl status (apache2, mariadb) ---"
      pct exec "$CT_ID" -- systemctl status apache2 mariadb --no-pager -l 2>&1 | tail -n 30
      echo "--- journalctl (letzte 40 Zeilen) ---"
      pct exec "$CT_ID" -- journalctl -u apache2 -u mariadb -n 40 --no-pager 2>&1 | tail -n 40
      echo "--- Apache/TYPO3-Logs ---"
      pct exec "$CT_ID" -- bash -c \
        'tail -n 40 /var/log/apache2/typo3-error.log 2>/dev/null; tail -n 40 /var/log/typo3-setup.log 2>/dev/null; find /var/www/typo3/var/log -maxdepth 1 -type f -exec tail -n 30 {} + 2>/dev/null' 2>&1 | tail -n 80
    fi
    echo "───────────────────────────────────────────────"
    echo "Voller Trace: ${ONE_LINER} --debug"
    echo -e "${RED}█████████████████████████████████████████████${NC}"
  } >&2
  exit "$ec"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

# ── Hilfe ───────────────────────────────────────────────────────────────────
print_help() {
  cat <<'EOF'
TYPO3 CMS – Proxmox-Installer (TYPO3 v14 LTS, Apache + PHP + MariaDB, LXC)

Installation:  bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)"

Optionen (hinter dem schließenden Anführungszeichen anhängen, z. B. ... " --id 150):
  --id ID              Container-ID (Default: nächste freie ID via pvesh)
  --hostname NAME      Container-Hostname (Default: typo3)
  --storage NAME       Storage für rootfs (Default: automatisch – Thin-Pool mit Reserve vor dir)
  --rootfs GB, --disk GB  Disk-Größe (Default: 10)
  --cores N            vCPUs (Default: 2)
  --memory MB          RAM (Default: 2048)
  --swap MB            Swap (Default: 1024)
  --bridge BR          Netzwerk-Bridge (Default: vmbr0)
  --ip CIDR            Statt DHCP, z. B. 10.120.1.50/24 (+ --gateway 10.120.1.1)
  --gateway GW         Gateway für statische IP
  --password PW        Root-Passwort des Containers (Default: generiert)
  --port PORT          Web-Port in Apache (Default: 8080)
  --admin-user NAME    TYPO3-Admin-Benutzer (System-Maintainer, Default: admin)
  --admin-password PW  TYPO3-Admin-Passwort (Default: generiert)
  --admin-email MAIL   E-Mail des Admin-Benutzers (Default: admin@typo3.local)
  --project-name NAME  TYPO3-Projektname (Default: TYPO3)
  --site-url URL       Basis-URL der Site (Default: http://<CT-IP>:<PORT>/)
  --db-name NAME       Datenbankname (Default: typo3)
  --db-user NAME       Datenbankbenutzer (Default: typo3)
  --db-password PW     Datenbankpasswort (Default: generiert)
  --typo3-version V    Composer-Constraint der Base-Distribution (Default: ^14.3 = v14 LTS)
  --yes / -y / --non-interactive  Rückfragen überspringen
  --update             TYPO3 im bestehenden Container per Composer aktualisieren
                       (Daten/Config bleiben erhalten; CT wird per Hostname gefunden)
  --status             Status, URL, Version und Zugangsdaten anzeigen
  --uninstall          Container stoppen und löschen (fragt nach, außer --yes)
  --force              Vorhandene TYPO3-Installation im Container neu aufsetzen
  --debug              Vollständiges bash -x-Trace

Env-Variablen für Automatisierung (mit --non-interactive):
  TYPO3_CT_ID/CTID, TYPO3_PORT, TYPO3_ADMIN_PASSWORD, TYPO3_DB_PASSWORD,
  TYPO3_ROOT_PASSWORD, TYPO3_MEMORY/RAM, TYPO3_CORES/CPU, TYPO3_DISK/DISK,
  TYPO3_STORAGE/STORAGE, TYPO3_IP/STATIC_IP, TYPO3_GATEWAY/GATEWAY

Modus:  Install (Default) / --update / --status / --uninstall
EOF
}

# ── Validierung ─────────────────────────────────────────────────────────────
valid_ipv4() {
  local ip="$1" o
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r -a o <<< "$ip"
  local n
  for n in "${o[@]}"; do
    ((10#$n <= 255)) || return 1
  done
  return 0
}

valid_cidr() {
  local cidr="$1" ip pr
  [[ "$cidr" == */* ]] || return 1
  ip="${cidr%/*}"; pr="${cidr#*/}"
  valid_ipv4 "$ip" || return 1
  [[ "$pr" =~ ^[0-9]+$ ]] || return 1
  ((pr >= 0 && pr <= 32))
}

valid_hostname() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}

# TYPO3-Default-Policy (CorePasswordValidator): min. 8, Groß/Klein/Ziffer/Sonderzeichen
valid_typo3_password() {
  local p="$1"
  [[ "$p" =~ [A-Z] ]] || return 1
  [[ "$p" =~ [a-z] ]] || return 1
  [[ "$p" =~ [0-9] ]] || return 1
  [[ "$p" =~ [^A-Za-z0-9] ]] || return 1
  return 0
}

parse_args() {
  local args=("$@")
  # `bash -c "SCRIPT" -- --update` setzt $0="--" und übergibt Optionen in $@;
  # `bash -c "SCRIPT" --update` setzt $0="--update" direkt. Beides abfangen.
  if [[ "$0" == -* && "$0" != "--" && "$0" != "-s" ]]; then
    args=("$0" "${args[@]}")
  fi
  if [[ ${#args[@]} -gt 0 && "${args[0]}" == "--" ]]; then
    args=("${args[@]:1}")
  fi

  local i=0 n=${#args[@]} opt val
  while [[ $i -lt $n ]]; do
    opt="${args[$i]}"
    case "$opt" in
      --id|--hostname|--storage|--rootfs|--disk|--cores|--memory|--swap|--bridge|--ip|--gateway|--password|--port|--admin-user|--admin-password|--admin-email|--project-name|--site-url|--db-name|--db-user|--db-password|--typo3-version)
        if [[ $((i + 1)) -ge $n ]]; then
          die "Option $opt braucht einen Wert (--help zeigt alle Optionen)."
        fi
        val="${args[$((i + 1))]}"
        i=$((i + 2))
        case "$opt" in
          --id)              CT_ID="$val" ;;
          --hostname)        CT_HOSTNAME="$val" ;;
          --storage)         CT_STORAGE="$val" ;;
          --rootfs|--disk)   CT_DISK="$val" ;;
          --cores)           CT_CORES="$val" ;;
          --memory)          CT_MEMORY="$val" ;;
          --swap)            CT_SWAP="$val" ;;
          --bridge)          CT_BRIDGE="$val" ;;
          --ip)              CT_IP="$val" ;;
          --gateway)         CT_GATEWAY="$val" ;;
          --password)        CT_PASSWORD="$val" ;;
          --port)            PORT="$val"; PORT_GIVEN=true ;;
          --admin-user)      ADMIN_USER="$val" ;;
          --admin-password)  ADMIN_PASSWORD="$val" ;;
          --admin-email)     ADMIN_EMAIL="$val" ;;
          --project-name)    PROJECT_NAME="$val" ;;
          --site-url)        SITE_URL="$val" ;;
          --db-name)         DB_NAME="$val" ;;
          --db-user)         DB_USER="$val" ;;
          --db-password)     DB_PASSWORD="$val" ;;
          --typo3-version)   TYPO3_CONSTRAINT="$val" ;;
        esac
        ;;
      --yes|-y|--non-interactive) ASSUME_YES=true; i=$((i + 1)) ;;
      --update)          MODE="update"; i=$((i + 1)) ;;
      --status)          MODE="status"; i=$((i + 1)) ;;
      --uninstall)       MODE="uninstall"; i=$((i + 1)) ;;
      --force)           FORCE=true; i=$((i + 1)) ;;
      --debug|-x)        set -x; i=$((i + 1)) ;;
      --help|-h)         print_help; exit 0 ;;
      *)                 die "Unbekannte Option: ${args[$i]} (--help zeigt alle Optionen)" ;;
    esac
  done

  validate_config
}

validate_config() {
  if ! [[ "$PORT" =~ ^[0-9]+$ ]] || ((PORT < 1 || PORT > 65535)); then
    die "Ungültiger Port: '$PORT' (1–65535 erwartet, z. B. --port 8080)"
  fi
  if ! [[ "$CT_CORES" =~ ^[0-9]+$ ]] || ((CT_CORES < 1 || CT_CORES > 64)); then
    die "Ungültige Core-Anzahl: '$CT_CORES' (1–64 erwartet)"
  fi
  if ! [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] || ((CT_MEMORY < 512)); then
    die "Ungültiger RAM-Wert: '$CT_MEMORY' (MB, mindestens 512)"
  fi
  if ! [[ "$CT_SWAP" =~ ^[0-9]+$ ]]; then
    die "Ungültiger Swap-Wert: '$CT_SWAP' (MB, 0 erlaubt)"
  fi
  if ! [[ "$CT_DISK" =~ ^[0-9]+$ ]] || ((CT_DISK < 8)); then
    die "Ungültige Disk-Größe: '$CT_DISK' (GB, mindestens 8 – Debian + PHP + MariaDB + TYPO3)"
  fi
  if ! valid_hostname "$CT_HOSTNAME"; then
    die "Ungültiger Hostname: '$CT_HOSTNAME' (lowercase a-z, 0-9, '-')"
  fi
  if [[ -n "$CT_ID" ]]; then
    if ! [[ "$CT_ID" =~ ^[0-9]+$ ]] || ((CT_ID < 100)); then
      die "Ungültige CT-ID: '$CT_ID' (numerisch, ≥ 100)"
    fi
  fi
  if [[ "$CT_IP" != "dhcp" ]] && ! valid_cidr "$CT_IP"; then
    die "Ungültige IP: '$CT_IP' (dhcp oder CIDR wie 10.120.1.50/24 erwartet)"
  fi
  if [[ -n "$CT_GATEWAY" ]] && ! valid_ipv4 "$CT_GATEWAY"; then
    die "Ungültiges Gateway: '$CT_GATEWAY' (IPv4 wie 10.120.1.1 erwartet)"
  fi
  if [[ -n "$CT_GATEWAY" && "$CT_IP" == "dhcp" ]]; then
    die "--gateway geht nur zusammen mit einer statischen --ip (z. B. --ip 10.120.1.50/24)."
  fi
  if ! [[ "$ADMIN_USER" =~ ^[A-Za-z0-9._-]{1,32}$ ]]; then
    die "Ungültiger Admin-Benutzer: '$ADMIN_USER' (a-z, A-Z, 0-9, . _ -; max. 32 Zeichen)"
  fi
  if [[ -n "$ADMIN_PASSWORD" ]]; then
    if [[ "$ADMIN_PASSWORD" =~ [[:space:]] ]] || ((${#ADMIN_PASSWORD} < 8 || ${#ADMIN_PASSWORD} > 128)); then
      die "Ungültiges Admin-Passwort (8–128 Zeichen, keine Leerzeichen)."
    fi
    if ! valid_typo3_password "$ADMIN_PASSWORD"; then
      die "Admin-Passwort erfüllt die TYPO3-Passwortrichtlinie nicht: mind. 8 Zeichen sowie Groß- und Kleinbuchstabe, Ziffer und Sonderzeichen."
    fi
  fi
  if ! [[ "$ADMIN_EMAIL" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]]; then
    die "Ungültige Admin-E-Mail: '$ADMIN_EMAIL'"
  fi
  local project_re='^[A-Za-z0-9._ -]{1,64}$'
  if ! [[ "$PROJECT_NAME" =~ $project_re ]]; then
    die "Ungültiger Projektname: '$PROJECT_NAME' (Buchstaben, Zahlen, Leerzeichen, . _ -; max. 64 Zeichen)"
  fi
  if ! [[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]]; then
    die "Ungültiger DB-Name: '$DB_NAME' (a-z, A-Z, 0-9, _; max. 64 Zeichen)"
  fi
  if ! [[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]]; then
    die "Ungültiger DB-Benutzer: '$DB_USER' (a-z, A-Z, 0-9, _; max. 32 Zeichen)"
  fi
  if [[ -n "$DB_PASSWORD" ]] && ! [[ "$DB_PASSWORD" =~ ^[A-Za-z0-9._@#%+=-]{8,128}$ ]]; then
    die "Ungültiges DB-Passwort (8–128 Zeichen: A-Z a-z 0-9 . _ @ # % + = -)."
  fi
  if [[ -n "$CT_PASSWORD" ]]; then
    if [[ "$CT_PASSWORD" =~ [[:space:]] ]] || ((${#CT_PASSWORD} < 4 || ${#CT_PASSWORD} > 128)); then
      die "Ungültiges Root-Passwort (4–128 Zeichen, keine Leerzeichen)."
    fi
  fi
  if [[ -n "$SITE_URL" ]] && ! [[ "$SITE_URL" =~ ^https?://[^[:space:]]+$ ]]; then
    die "Ungültige Site-URL: '$SITE_URL' (http://… oder https://… erwartet)"
  fi
  local constraint_re='^[A-Za-z0-9^~.*|><=_-]+$'
  if ! [[ "$TYPO3_CONSTRAINT" =~ $constraint_re ]]; then
    die "Ungültige TYPO3-Version/Constraint: '$TYPO3_CONSTRAINT' (z. B. ^14.3)"
  fi
}

# ── Root-/Umgebungsprüfung ──────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root auf dem Proxmox-Host ausführen (sudo -i)."
  command -v pct >/dev/null 2>&1 || die "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
  TMP_DIR=$(mktemp -d /tmp/typo3-installer.XXXXXX)
}

# ── Host-Helfer ─────────────────────────────────────────────────────────────
host_arch() {
  case "$(uname -m 2>/dev/null || echo unbekannt)" in
    x86_64)        echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *)             echo "" ;;
  esac
}

gen_pass() {
  local n="${1:-20}" p=""
  while ((${#p} < n)); do
    p+=$(openssl rand -base64 48 2>/dev/null | tr -dc 'A-Za-z0-9' || true)
    [[ -n "$p" ]] || p="TyPo3Fallback$(date +%s)"
  done
  printf '%s' "${p:0:$n}"
}

find_free_id() {
  local id="" used
  if command -v pvesh >/dev/null 2>&1; then
    id=$(pvesh get /cluster/nextid 2>/dev/null | tr -d '[:space:]' || true)
  fi
  if [[ "$id" =~ ^[0-9]+$ && "$id" -ge 100 ]]; then
    echo "$id"
    return 0
  fi
  used=$({ pct list 2>/dev/null; qm list 2>/dev/null; } | awk 'NR>1 {print $1}' || true)
  id=100
  while grep -qx "$id" <<< "$used"; do
    id=$((id + 1))
  done
  echo "$id"
}

validate_ctid_free() {
  local id="$1"
  [[ "$id" =~ ^[0-9]+$ ]] || { err "CTID muss numerisch sein."; return 1; }
  ((id >= 100 && id <= 999999999)) || { err "CTID muss zwischen 100 und 999999999 liegen."; return 1; }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    err "ID $id ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

find_ct_id_by_hostname() {
  pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" 'NR>1 && $NF==h {print $1; exit}' || true
}

resolve_ct_id() {
  if [[ -n "$CT_ID" ]]; then
    if pct status "$CT_ID" &>/dev/null; then
      echo "$CT_ID"
    else
      warn "Kein Container mit ID $CT_ID gefunden." >&2
    fi
    return 0
  fi
  find_ct_id_by_hostname
}

ensure_ct_running() {
  local id="$1" state
  state=$(pct status "$id" 2>/dev/null || echo "unknown")
  if [[ "$state" == *"running"* ]]; then
    return 0
  fi
  warn "Container $id läuft nicht (Status: ${state}) – starte ihn ..."
  pct start "$id" >/dev/null 2>&1 || true
  local i
  for i in $(seq 1 30); do
    if pct status "$id" 2>/dev/null | grep -q running; then
      return 0
    fi
    sleep 1
  done
  die "Container $id konnte nicht gestartet werden (pct start $id)."
}

wait_for_ct_network() {
  local id="$1" tries=0 ip=""
  info "Warte auf Netzwerk im Container (DHCP) ..."
  while (( tries < 60 )); do
    ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
    if [[ -z "$ip" ]]; then
      ip=$(pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    fi
    if [[ -n "$ip" ]]; then
      CT_IP_ADDR="$ip"
      ok "Container-IP: $ip"
      return 0
    fi
    tries=$((tries + 1))
    sleep 1
  done
  err "Container hat nach 60 s keine IPv4-Adresse bekommen."
  info "Prüfe: pct exec $id -- ip a  und DHCP am Bridge-Interface ($CT_BRIDGE)"
  return 1
}

get_ct_ip() {
  local id="$1" ip=""
  ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
  if [[ -z "$ip" ]]; then
    ip=$(pct exec "$id" -- ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
  fi
  printf '%s' "$ip"
}

verify_ct_dns() {
  local id="$1" ok_count=0 tries=0
  info "Prüfe DNS im Container (3x hintereinander) ..."
  while (( tries < 15 )); do
    if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      ok_count=$((ok_count + 1))
      if (( ok_count >= 3 )); then
        ok "DNS im Container funktioniert (3x bestätigt)"
        return 0
      fi
    else
      ok_count=0
    fi
    tries=$((tries + 1))
    sleep 1
  done

  local host_ns ns_list
  host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -n1 || true)
  ns_list="${host_ns:+$host_ns }1.1.1.1 8.8.8.8 9.9.9.9"
  warn "DNS im Container defekt – schreibe Fallback-Nameserver ($ns_list)"
  # shellcheck disable=SC2086  # ns_list soll in Wörter zerfallen
  pct exec "$id" -- sh -c "printf 'nameserver %s\n' $ns_list > /etc/resolv.conf" || true
  pct exec "$id" -- bash -c 'mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf "make_resolv_conf() { :; }\n" > /etc/dhcp/dhclient-enter-hooks.d/no-dns' || true
  if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
    ok "DNS-Fallback aktiv und gegen DHCP-Überschreiben geschützt"
    return 0
  fi
  die "DNS im Container weiterhin ohne Funktion (auch mit Fallback).
  Prüfe: pct exec $id -- cat /etc/resolv.conf && pct exec $id -- ping -c2 1.1.1.1
  Firewall/Router: ausgehende DNS-Anfragen (Port 53) im Bridge-Netz erlauben."
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
select_storage() {
  if [[ -n "$CT_STORAGE" ]]; then
    if ! pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$CT_STORAGE"; then
      die "Storage '$CT_STORAGE' existiert nicht oder unterstützt kein rootdir."
    fi
    warn "Storage '${CT_STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
    return
  fi

  # pvesm status: Name Type Status Total Used Available %. PVE 9 druckt KiB
  # (Header enthält "KiB"), ältere Versionen Bytes – der Header verrät die Einheit.
  local -a rows=()
  mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4
      avail = $(NF-1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }')

  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  local row name type total_gb avail_gb reserve_gb fits
  for row in "${rows[@]}"; do
    read -r name type total_gb avail_gb <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        # Thin-Pool nur wählen, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben.
        reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_DISK" -v r="$reserve_gb" \
          'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        ((fits)) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$CT_DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? "1" : "0" }')
        ((fits)) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
        ;;
    esac
  done

  if [[ -n "$thin_pick" ]]; then
    CT_STORAGE="$thin_pick"
    info "Storage automatisch gewählt: ${CT_STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    CT_STORAGE="$other_pick"
    info "Storage automatisch gewählt: ${CT_STORAGE} (${other_pick_avail} GB frei)"
    info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${CT_STORAGE}."
  else
    err "Kein Storage hat genug freien Platz für ${CT_DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    info "pvesm status prüfen, aufräumen, kleineres --disk wählen oder --storage explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  local arch volid tpl
  arch=$(host_arch)
  [[ -n "$arch" ]] || die "Host-Architektur nicht unterstützt/erkennbar ($(uname -m))."

  # Bevorzugt Debian 13 (PHP 8.4), Fallback Debian 12 (PHP 8.2 erfüllt TYPO3 ^8.2).
  volid=$(pveam list local 2>/dev/null | awk '{print $1}' \
    | grep -E "debian-1[23]-standard_.*_${arch}\.(tar\.zst|tar\.xz)$" | sort -V | tail -n1 || true)

  if [[ -z "$volid" ]]; then
    info "Aktualisiere Template-Liste (pveam update)"
    pveam update >/dev/null 2>&1 || true

    tpl=$(pveam available --section system 2>/dev/null | awk '{print $2}' \
      | grep -E "^debian-13-standard_.*_${arch}\.(tar\.zst|tar\.xz)$" | sort -V | tail -n1 || true)
    if [[ -z "$tpl" ]]; then
      tpl=$(pveam available --section system 2>/dev/null | awk '{print $2}' \
        | grep -E "^debian-12-standard_.*_${arch}\.(tar\.zst|tar\.xz)$" | sort -V | tail -n1 || true)
    fi
    [[ -n "$tpl" ]] || die "Kein Debian-12/13-Template für Architektur ${arch} in 'pveam available' gefunden."

    info "Lade Template ${tpl}"
    pveam download local "$tpl" >/dev/null 2>&1 || true
    volid=$(pveam list local 2>/dev/null | awk '{print $1}' | grep -F "$tpl" | head -n1 || true)
    [[ -n "$volid" ]] || die "Template ${tpl} wurde nicht in Storage 'local' gefunden (pveam list local)."
    TEMPLATE_VOLID="$volid"
  else
    TEMPLATE_VOLID="$volid"
  fi
  ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container ───────────────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${CT_BRIDGE}"
  if [[ "$CT_IP" != "dhcp" ]]; then
    net+=",ip=${CT_IP}"
    [[ -n "$CT_GATEWAY" ]] && net+=",gw=${CT_GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CT_ID" "$TEMPLATE_VOLID"
    --hostname "$CT_HOSTNAME"
    --cores "$CT_CORES"
    --memory "$CT_MEMORY"
    --swap "$CT_SWAP"
    --rootfs "${CT_STORAGE}:${CT_DISK}"
    --net0 "$net"
    --unprivileged 1
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --password "$CT_PASSWORD"
    --description "${APP_TITLE} – ${UPSTREAM_REPO_URL}"
  )

  info "Erstelle Container ${CT_ID} (${CT_HOSTNAME}): ${CT_CORES} vCPU, ${CT_MEMORY} MB RAM, ${CT_DISK} GB Disk, ${CT_STORAGE}"
  pct create "${args[@]}"
  ok "Container ${CT_ID} erstellt"
}

verify_ct_started() {
  local id="$1" state out=""
  state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
  if [[ "$state" == "running" ]]; then
    ok "Container $id läuft (Status: running)"
    return 0
  fi
  warn "Container $id läuft nicht (Status: ${state:-unbekannt}) – versuche pct start ..."
  out=$(pct start "$id" 2>&1 || true)
  local i
  for i in $(seq 1 10); do
    sleep 1
    state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
    if [[ "$state" == "running" ]]; then
      warn "Container $id läuft nach manuellem pct start."
      return 0
    fi
  done
  die "Container $id startet nicht.
  pct start sagte: ${out:-<keine Ausgabe>}
  Häufigste Ursache: Template-Architektur ≠ Host-Architektur ($(uname -m) → $(host_arch || echo unbekannt)).
  Manuell prüfen: pct start $id && pct status $id"
}

# ── Verifikation ────────────────────────────────────────────────────────────
http_check() { # URL MARKER [FOLLOW] – gibt "CODE" zurück, Body in $HTTP_BODY
  local url="$1" marker="$2" follow="${3:-1}" resp=""
  HTTP_BODY=""
  local -a curl_args=(-s --max-time 8 -w $'\n%{http_code}')
  [[ "$follow" == "1" ]] && curl_args+=(-L)
  resp=$(curl "${curl_args[@]}" "$url" 2>/dev/null || true)
  HTTP_CODE="${resp##*$'\n'}"
  HTTP_BODY="${resp%$'\n'*}"
  [[ -n "$HTTP_CODE" ]] || HTTP_CODE="000"
  if [[ "$HTTP_CODE" == "200" ]] && grep -qiE -- "$marker" <<< "$HTTP_BODY"; then
    return 0
  fi
  return 1
}

verify_installation() {
  CURRENT_STAGE="Verifikation"
  local ct="$1" ip="$2" port="$3" ok_flag=1 svc
  [[ -n "$ip" ]] || die "Keine IP für Container $ct – Verifikation nicht möglich."

  for svc in mariadb apache2; do
    if pct exec "$ct" -- systemctl is-active --quiet "$svc"; then
      ok "Service ${svc} ist aktiv"
    else
      err "Service ${svc} ist NICHT aktiv"
      ok_flag=0
    fi
  done

  # Web-UI braucht nach dem Start ggf. ein paar Sekunden.
  local i frontend_ok=0 backend_ok=0
  for i in $(seq 1 30); do
    if http_check "http://${ip}:${port}/" 'Welcome to your default website|TYPO3'; then
      frontend_ok=1
      break
    fi
    sleep 1
  done
  if ((frontend_ok)); then
    ok "Frontend antwortet unter http://${ip}:${port}/ (HTTP 200, TYPO3-Seite)"
  else
    err "Frontend antwortet nicht wie erwartet auf Port ${port} (letzter HTTP-Code: ${HTTP_CODE:-000})"
    ok_flag=0
  fi

  for i in $(seq 1 10); do
    if http_check "http://${ip}:${port}/typo3/" 'TYPO3|login|Anmelden'; then
      backend_ok=1
      break
    fi
    sleep 1
  done
  if ((backend_ok)); then
    ok "Backend antwortet unter http://${ip}:${port}/typo3/"
  else
    err "Backend antwortet nicht wie erwartet unter http://${ip}:${port}/typo3/ (HTTP-Code: ${HTTP_CODE:-000})"
    ok_flag=0
  fi

  if ((ok_flag == 0)); then
    info "---- Diagnose ----"
    pct exec "$ct" -- systemctl status apache2 mariadb --no-pager -l 2>&1 | tail -n 30 || true
    pct exec "$ct" -- journalctl -u apache2 -u mariadb -n 60 --no-pager 2>&1 | tail -n 60 || true
    pct exec "$ct" -- bash -c 'tail -n 60 /var/log/apache2/typo3-error.log 2>/dev/null; tail -n 80 /var/log/typo3-setup.log 2>/dev/null; find /var/www/typo3/var/log -maxdepth 1 -type f -exec tail -n 50 {} + 2>/dev/null' 2>&1 || true
    die "Verifikation fehlgeschlagen – siehe Ausgabe oben."
  fi
}

# ── In-Container-Script ─────────────────────────────────────────────────────
write_inner_script() {
  cat > "$TMP_DIR/typo3-setup-inner.sh" <<'INNEREOF'
#!/usr/bin/env bash
# In-Container-Setup für TYPO3 CMS – wird per `pct exec` als root ausgeführt.
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
umask 022

log()  { echo ">>> $*"; }
ok()   { echo "    ✔ $*"; }
die()  { echo "✘ $*" >&2; exit 1; }
on_error() { echo "✘ Inner-Setup-Fehler: Exit $? in Zeile $LINENO: $BASH_COMMAND" >&2; }
trap on_error ERR

APP_DIR=/var/www/typo3
BASE_DIST=typo3/cms-base-distribution
ENV_FILE=/etc/typo3/install.env
CRED_FILE=/root/typo3-credentials.txt
SERVICE_USER=www-data

: "${TYPO3_MODE:?TYPO3_MODE fehlt}"
: "${TYPO3_PORT:?TYPO3_PORT fehlt}"
[[ "$TYPO3_PORT" =~ ^[0-9]+$ ]] || die "Ungültiger Port: $TYPO3_PORT"

TYPO3_CONSTRAINT="${TYPO3_CONSTRAINT:-^14.3}"
TYPO3_ADMIN_USER="${TYPO3_ADMIN_USER:-admin}"
TYPO3_ADMIN_EMAIL="${TYPO3_ADMIN_EMAIL:-admin@typo3.local}"
TYPO3_PROJECT_NAME="${TYPO3_PROJECT_NAME:-TYPO3}"
TYPO3_DB_NAME="${TYPO3_DB_NAME:-typo3}"
TYPO3_DB_USER="${TYPO3_DB_USER:-typo3}"
TYPO3_HOSTNAME="${TYPO3_HOSTNAME:-typo3}"

# Gespeicherte Werte (idempotenter Re-Run / Update)
STORED_PORT="" STORED_CONSTRAINT="" STORED_ADMIN_USER="" STORED_ADMIN_EMAIL=""
STORED_PROJECT_NAME="" STORED_DB_NAME="" STORED_DB_USER=""
STORED_ADMIN_PASSWORD="" STORED_DB_PASSWORD="" STORED_SITE_URL="" STORED_VERSION=""
if [ -f "$ENV_FILE" ]; then
  # shellcheck disable=SC1090
  . "$ENV_FILE"
fi

ADMIN_PASSWORD="${STORED_ADMIN_PASSWORD:-${TYPO3_ADMIN_PASSWORD:-}}"
DB_PASSWORD="${STORED_DB_PASSWORD:-${TYPO3_DB_PASSWORD:-}}"
DB_NAME="${STORED_DB_NAME:-$TYPO3_DB_NAME}"
DB_USER="${STORED_DB_USER:-$TYPO3_DB_USER}"
ADMIN_USER="${STORED_ADMIN_USER:-$TYPO3_ADMIN_USER}"
ADMIN_EMAIL="${STORED_ADMIN_EMAIL:-$TYPO3_ADMIN_EMAIL}"
PROJECT_NAME="${STORED_PROJECT_NAME:-$TYPO3_PROJECT_NAME}"
CONSTRAINT="${STORED_CONSTRAINT:-$TYPO3_CONSTRAINT}"
PORT="${STORED_PORT:-$TYPO3_PORT}"
SITE_URL="${TYPO3_SITE_URL:-${STORED_SITE_URL:-}}"

run_www() {
  runuser -u "$SERVICE_USER" -- env \
    HOME=/var/www \
    COMPOSER_HOME=/var/www/.composer \
    COMPOSER_CACHE_DIR=/var/www/.composer/cache \
    COMPOSER_MEMORY_LIMIT=-1 \
    COMPOSER_ALLOW_SUPERUSER=1 \
    "$@"
}

core_version() {
  php -r '$j=json_decode(@file_get_contents("/var/www/typo3/vendor/composer/installed.json"), true); $p=is_array($j) ? ($j["packages"] ?? $j) : []; foreach ($p as $x) { if (($x["name"] ?? "") === "typo3/cms-core") { echo $x["version"]; break; } }' 2>/dev/null || true
}

log "Zeitzone und Hostname einrichten ..."
if command -v timedatectl >/dev/null 2>&1; then
  timedatectl set-timezone Europe/Berlin >/dev/null 2>&1 || true
fi
if ! grep -qE "[[:space:]]${TYPO3_HOSTNAME}([[:space:]]|$)" /etc/hosts 2>/dev/null; then
  echo "127.0.1.1 ${TYPO3_HOSTNAME}" >> /etc/hosts
fi

# ── Update-Modus ────────────────────────────────────────────────────────────
if [ "$TYPO3_MODE" = "update" ]; then
  log "TYPO3-Update im Container (Composer) ..."
  [ -f "$APP_DIR/composer.json" ] || die "Kein TYPO3-Projekt unter $APP_DIR gefunden."
  systemctl enable --now mariadb >/dev/null 2>&1 || systemctl start mariadb || true
  for _i in $(seq 1 30); do
    mariadb-admin ping --silent >/dev/null 2>&1 && break
    sleep 1
  done
  [ -d /var/www/.composer ] || install -d -o "$SERVICE_USER" -g "$SERVICE_USER" /var/www/.composer /var/www/.composer/cache
  ( cd "$APP_DIR" && run_www composer update --no-dev --no-interaction --prefer-dist --no-progress )
  chown -R "$SERVICE_USER:$SERVICE_USER" "$APP_DIR"

  HT_TPL="$APP_DIR/vendor/typo3/cms-install/Resources/Private/FolderStructureTemplateFiles/root-htaccess"
  if [ ! -f "$APP_DIR/public/.htaccess" ] && [ -f "$HT_TPL" ]; then
    cp "$HT_TPL" "$APP_DIR/public/.htaccess"
    chown "$SERVICE_USER:$SERVICE_USER" "$APP_DIR/public/.htaccess"
  fi
  [ -f "$APP_DIR/config/system/settings.php" ] && chmod 640 "$APP_DIR/config/system/settings.php"
  SITE_TS="$APP_DIR/config/sites/main/setup.typoscript"
  if [ -f "$SITE_TS" ] && ! grep -q '^page.meta.viewport' "$SITE_TS"; then
    printf '\npage.meta.viewport = width=device-width, initial-scale=1\n' >> "$SITE_TS"
    chown "$SERVICE_USER:$SERVICE_USER" "$SITE_TS"
  fi

  run_www "$APP_DIR/vendor/bin/typo3" cache:flush >/dev/null 2>&1 || true
  systemctl enable apache2 >/dev/null 2>&1 || true
  systemctl restart apache2

  CORE_VERSION=$(core_version)
  if [ -n "${CORE_VERSION:-}" ] && [ -f "$ENV_FILE" ]; then
    sed -i "s/^STORED_VERSION=.*/STORED_VERSION='${CORE_VERSION}'/" "$ENV_FILE" || true
  fi
  log "Update abgeschlossen. TYPO3 ${CORE_VERSION:-${STORED_VERSION:-unbekannt}}."
  exit 0
fi

# ── Installation ────────────────────────────────────────────────────────────
: "${ADMIN_PASSWORD:?Admin-Passwort fehlt}"
: "${DB_PASSWORD:?DB-Passwort fehlt}"
[ -n "$SITE_URL" ] || die "Site-URL fehlt."
[[ "$ADMIN_PASSWORD" != *[[:space:]]* ]] || die "Admin-Passwort enthält Leerzeichen."
[[ "$ADMIN_PASSWORD" =~ [A-Z] && "$ADMIN_PASSWORD" =~ [a-z] && "$ADMIN_PASSWORD" =~ [0-9] && "$ADMIN_PASSWORD" =~ [^A-Za-z0-9] ]] \
  || die "Admin-Passwort erfüllt die TYPO3-Passwortrichtlinie nicht (Groß/Klein/Ziffer/Sonderzeichen)."
[[ "$DB_PASSWORD" =~ ^[A-Za-z0-9._@#%+=-]{8,128}$ ]] || die "DB-Passwort enthält unzulässige Zeichen."
[[ "$DB_NAME" =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "Ungültiger DB-Name: $DB_NAME"
[[ "$DB_USER" =~ ^[A-Za-z0-9_]{1,32}$ ]] || die "Ungültiger DB-Benutzer: $DB_USER"

# DNS: Host-Resolver übernehmen und gegen DHCP-Überschreiben schützen
if [ -n "${TYPO3_HOST_DNS:-}" ]; then
  log "DNS festschreiben (${TYPO3_HOST_DNS}, 1.1.1.1, 9.9.9.9) ..."
  mkdir -p /etc/dhcp/dhclient-enter-hooks.d
  printf '# TYPO3-Proxmox: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' \
    > /etc/dhcp/dhclient-enter-hooks.d/no-dns
  { echo "nameserver ${TYPO3_HOST_DNS}"; echo "nameserver 1.1.1.1"; echo "nameserver 9.9.9.9"; } > /etc/resolv.conf
fi
chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true

# apt-Sandbox: _apt muss DNS auflösen können, sonst als root laufen lassen
APT_OPTS=(-o Acquire::Retries=3)
if command -v runuser >/dev/null 2>&1 && id _apt >/dev/null 2>&1; then
  if ! runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
    chmod 0644 /etc/resolv.conf /etc/hosts /etc/nsswitch.conf 2>/dev/null || true
    if ! runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
      APT_OPTS+=(-o APT::Sandbox::User=root)
      mkdir -p /etc/apt/apt.conf.d
      printf 'APT::Sandbox::User "root";\n' > /etc/apt/apt.conf.d/99typo3-sandbox
    fi
  fi
fi

log "Pakete installieren (Apache, PHP, MariaDB, Composer, ImageMagick) ..."
apt-get "${APT_OPTS[@]}" update -qq
apt-get "${APT_OPTS[@]}" install -y -qq --no-install-recommends \
  apache2 \
  libapache2-mod-php \
  php-cli \
  php-mysql \
  php-intl \
  php-gd \
  php-mbstring \
  php-xml \
  php-zip \
  php-curl \
  composer \
  mariadb-server \
  mariadb-client \
  imagemagick \
  unzip \
  git \
  ca-certificates \
  curl \
  openssl
apt-get clean
php -v | head -n1

if ! php -r 'exit(version_compare(PHP_VERSION, "8.2.0", ">=") ? 0 : 1);'; then
  die "PHP >= 8.2 erforderlich (gefunden: $(php -r 'echo PHP_VERSION;' 2>/dev/null || echo unbekannt))."
fi

log "MariaDB starten und Datenbank vorbereiten ..."
systemctl enable --now mariadb >/dev/null 2>&1 || systemctl start mariadb || true
for _i in $(seq 1 30); do
  mariadb-admin ping --silent >/dev/null 2>&1 && break
  sleep 1
done
mariadb-admin ping --silent >/dev/null 2>&1 || die "MariaDB nimmt keine Verbindungen an."

mariadb -e "CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
mariadb -e "CREATE USER IF NOT EXISTS '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';"
mariadb -e "ALTER USER '${DB_USER}'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';"
mariadb -e "GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'localhost'; FLUSH PRIVILEGES;"
ok "Datenbank ${DB_NAME} und Benutzer ${DB_USER} bereit."

log "PHP-Konfiguration (TYPO3-Empfehlungen) ..."
for _d in /etc/php/*/apache2/conf.d /etc/php/*/cli/conf.d; do
  [ -d "$_d" ] || continue
  cat > "$_d/99-typo3.ini" <<'PHPINI'
memory_limit = 512M
upload_max_filesize = 64M
post_max_size = 64M
max_execution_time = 240
max_input_vars = 5000
date.timezone = Europe/Berlin
PHPINI
done

# Composer-Projekt installieren (bei Re-Run überspringen)
if [ -f "$APP_DIR/composer.json" ] && [ -d "$APP_DIR/vendor" ]; then
  log "TYPO3-Projekt existiert bereits – überspringe Create-Project."
else
  if [ -d "$APP_DIR" ] && [ -n "$(ls -A "$APP_DIR" 2>/dev/null || true)" ]; then
    log "Unvollständiges Projektverzeichnis wird geleert: $APP_DIR"
    find "$APP_DIR" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  fi
  install -d -o "$SERVICE_USER" -g "$SERVICE_USER" "$APP_DIR"
  install -d -o "$SERVICE_USER" -g "$SERVICE_USER" /var/www/.composer /var/www/.composer/cache
  log "TYPO3 ${CONSTRAINT} per Composer installieren (dauert einige Minuten) ..."
  ( cd /var/www && run_www composer create-project --no-interaction --no-dev --prefer-dist --no-progress "${BASE_DIST}:${CONSTRAINT}" "$APP_DIR" )
fi
chown -R "$SERVICE_USER:$SERVICE_USER" "$APP_DIR"

# Setup nur beim ersten Mal bzw. wenn die Installation unvollständig ist
DB_TABLES=$(mariadb -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB_NAME}';" 2>/dev/null || echo 0)
PAGES_EXISTS=$(mariadb -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='${DB_NAME}' AND table_name='pages';" 2>/dev/null || echo 0)
NEED_SETUP=1
if [ -f "$APP_DIR/config/system/settings.php" ] && [ "${PAGES_EXISTS:-0}" = "1" ]; then
  NEED_SETUP=0
fi

if [ "$NEED_SETUP" = "1" ]; then
  if [ "${DB_TABLES:-0}" -gt 0 ]; then
    log "Unvollständige Vorinstallation erkannt – setze Datenbank ${DB_NAME} zurück."
    mariadb -e "DROP DATABASE \`${DB_NAME}\`; CREATE DATABASE \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'localhost'; FLUSH PRIVILEGES;"
  fi
  log "TYPO3-Setup (nicht-interaktiv: DB, Admin-Benutzer, Basis-Site) ..."
  (
    cd "$APP_DIR"
    runuser -u "$SERVICE_USER" -- env \
      HOME=/var/www \
      TYPO3_SETUP_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
      TYPO3_DB_PASSWORD="$DB_PASSWORD" \
      ./vendor/bin/typo3 setup --no-interaction --force \
        --driver=mysqli \
        --host=localhost \
        --port=3306 \
        --dbname="$DB_NAME" \
        --username="$DB_USER" \
        --admin-username="$ADMIN_USER" \
        --admin-email="$ADMIN_EMAIL" \
        --project-name="$PROJECT_NAME" \
        --server-type=apache \
        --create-site="$SITE_URL"
  )
  chown -R "$SERVICE_USER:$SERVICE_USER" "$APP_DIR"
else
  log "TYPO3 ist bereits eingerichtet (settings.php + pages vorhanden) – überspringe Setup."
fi

[ -f "$APP_DIR/config/system/settings.php" ] || die "settings.php wurde nicht erzeugt."
chmod 640 "$APP_DIR/config/system/settings.php"

HT_TPL="$APP_DIR/vendor/typo3/cms-install/Resources/Private/FolderStructureTemplateFiles/root-htaccess"
if [ ! -f "$APP_DIR/public/.htaccess" ] && [ -f "$HT_TPL" ]; then
  cp "$HT_TPL" "$APP_DIR/public/.htaccess"
  chown "$SERVICE_USER:$SERVICE_USER" "$APP_DIR/public/.htaccess"
fi
[ -f "$APP_DIR/public/.htaccess" ] || die ".htaccess fehlt in $APP_DIR/public."

# Mobile: Default-Site ohne Viewport-Meta rendert auf Handys mit 980-px-Layoutviewport
SITE_TS="$APP_DIR/config/sites/main/setup.typoscript"
if [ -f "$SITE_TS" ] && ! grep -q '^page.meta.viewport' "$SITE_TS"; then
  printf '\npage.meta.viewport = width=device-width, initial-scale=1\n' >> "$SITE_TS"
  chown "$SERVICE_USER:$SERVICE_USER" "$SITE_TS"
fi
# Install-Tool entsperren (TYPO3 sperrt es nach dem Setup sofort; Auto-Lock nach Logout/1 h)
if [ -d "$APP_DIR/var/transient" ]; then
  runuser -u "$SERVICE_USER" -- touch "$APP_DIR/var/transient/ENABLE_INSTALL_TOOL" 2>/dev/null || true
fi
run_www "$APP_DIR/vendor/bin/typo3" cache:flush >/dev/null 2>&1 || true

log "Apache konfigurieren (Port ${PORT}, DocumentRoot ${APP_DIR}/public) ..."
cat > /etc/apache2/ports.conf <<APACHEPORTS
Listen ${PORT}
APACHEPORTS
cat > /etc/apache2/sites-available/typo3.conf <<APACHECONF
<VirtualHost *:${PORT}>
    ServerName ${TYPO3_HOSTNAME}
    DocumentRoot ${APP_DIR}/public

    <Directory ${APP_DIR}/public>
        Options +FollowSymLinks -Indexes
        AllowOverride All
        Require all granted
    </Directory>

    ErrorLog \${APACHE_LOG_DIR}/typo3-error.log
    CustomLog \${APACHE_LOG_DIR}/typo3-access.log combined
</VirtualHost>
APACHECONF
a2dissite 000-default >/dev/null 2>&1 || true
a2ensite typo3 >/dev/null
a2enmod rewrite headers expires deflate filter setenvif mime >/dev/null 2>&1 || true
apache2ctl configtest
systemctl enable apache2 >/dev/null 2>&1 || true
systemctl restart apache2

CORE_VERSION=$(core_version)
[ -n "$CORE_VERSION" ] || CORE_VERSION="unbekannt"
log "Zugangsdaten speichern ..."
mkdir -p /etc/typo3
cat > "$ENV_FILE" <<ENVFILE
STORED_PORT='${PORT}'
STORED_CONSTRAINT='${CONSTRAINT}'
STORED_ADMIN_USER='${ADMIN_USER}'
STORED_ADMIN_EMAIL='${ADMIN_EMAIL}'
STORED_PROJECT_NAME='${PROJECT_NAME}'
STORED_DB_NAME='${DB_NAME}'
STORED_DB_USER='${DB_USER}'
STORED_ADMIN_PASSWORD='${ADMIN_PASSWORD}'
STORED_DB_PASSWORD='${DB_PASSWORD}'
STORED_SITE_URL='${SITE_URL}'
STORED_VERSION='${CORE_VERSION}'
ENVFILE
chmod 600 "$ENV_FILE"
chown root:root "$ENV_FILE"

cat > "$CRED_FILE" <<CREDFILE
TYPO3 CMS – Zugangsdaten (Container ${TYPO3_HOSTNAME})
======================================================
Frontend      : http://<CT-IP>:${PORT}/
Backend       : http://<CT-IP>:${PORT}/typo3/
Admin-Benutzer: ${ADMIN_USER}
Admin-Passwort: ${ADMIN_PASSWORD}
Install-Tool  : http://<CT-IP>:${PORT}/typo3/install.php (Passwort = Admin-Passwort)
Datenbank     : ${DB_NAME} (Benutzer ${DB_USER})
DB-Passwort   : ${DB_PASSWORD}
Projektordner : ${APP_DIR}
TYPO3-Version : ${CORE_VERSION}
CREDFILE
chmod 600 "$CRED_FILE"
chmod 600 /var/log/typo3-setup.log 2>/dev/null || true

ok "TYPO3 ${CORE_VERSION} installiert (Port ${PORT}, Site ${SITE_URL})."
INNEREOF
}

run_inner_setup() {
  local ct_id="$1" mode="$2" ip="$3" port="$4"
  CURRENT_STAGE="App-Installation"
  header "⚙️  TYPO3 im Container ${ct_id} einrichten (Modus: ${mode})"
  write_inner_script
  pct push "$ct_id" "$TMP_DIR/typo3-setup-inner.sh" /root/typo3-setup-inner.sh

  local host_dns=""
  host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -n1 || true)

  local -a env_args=(
    TYPO3_MODE="$mode"
    TYPO3_PORT="$port"
    TYPO3_CONSTRAINT="$TYPO3_CONSTRAINT"
    TYPO3_ADMIN_USER="$ADMIN_USER"
    TYPO3_ADMIN_EMAIL="$ADMIN_EMAIL"
    TYPO3_PROJECT_NAME="$PROJECT_NAME"
    TYPO3_DB_NAME="$DB_NAME"
    TYPO3_DB_USER="$DB_USER"
    TYPO3_HOSTNAME="$CT_HOSTNAME"
  )
  if [[ "$mode" == "install" ]]; then
    env_args+=(
      TYPO3_SITE_URL="$SITE_URL"
      TYPO3_HOST_DNS="${host_dns:-1.1.1.1}"
    )
    env_args+=(TYPO3_ADMIN_PASSWORD="$ADMIN_PASSWORD")
    env_args+=(TYPO3_DB_PASSWORD="$DB_PASSWORD")
  fi

  # pipefail, damit ein Inner-Crash nicht durch `tee` maskiert wird.
  pct exec "$ct_id" -- env "${env_args[@]}" bash -c \
    'set -o pipefail; bash /root/typo3-setup-inner.sh 2>&1 | tee /var/log/typo3-setup.log'
  [ "$mode" = "update" ] || rm -f "$TMP_DIR/typo3-setup-inner.sh" 2>/dev/null || true
}

# ── Zugangsdaten aus dem Container ──────────────────────────────────────────
get_ct_env() { # <ct-id> <KEY>
  local ct_id="$1" key="$2"
  case "$key" in
    STORED_PORT|STORED_CONSTRAINT|STORED_ADMIN_USER|STORED_ADMIN_EMAIL|STORED_PROJECT_NAME|STORED_DB_NAME|STORED_DB_USER|STORED_ADMIN_PASSWORD|STORED_DB_PASSWORD|STORED_SITE_URL|STORED_VERSION) ;;
    *) return 0 ;;
  esac
  pct exec "$ct_id" -- sed -n "s/^${key}='\(.*\)'/\1/p" /etc/typo3/install.env 2>/dev/null | head -n1 || true
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
summary() {
  local ct="${CT_ID:-}" ip="${CT_IP_ADDR:-}" port="${PORT}"
  if [[ -z "$ct" ]] || ! pct status "$ct" &>/dev/null; then
    return 0
  fi
  [[ -n "$ip" ]] || ip=$(get_ct_ip "$ct")
  if ! $PORT_GIVEN; then
    local sp; sp=$(get_ct_env "$ct" STORED_PORT || true)
    [[ -n "$sp" ]] && port="$sp"
  fi
  local a_user db_name db_user db_pass
  a_user=$(get_ct_env "$ct" STORED_ADMIN_USER || true); a_user="${a_user:-${ADMIN_USER:-admin}}"
  db_name=$(get_ct_env "$ct" STORED_DB_NAME || true); db_name="${db_name:-${DB_NAME:-typo3}}"
  db_user=$(get_ct_env "$ct" STORED_DB_USER || true); db_user="${db_user:-${DB_USER:-typo3}}"
  db_pass=$(get_ct_env "$ct" STORED_DB_PASSWORD || true); db_pass="${db_pass:-${DB_PASSWORD:-}}"
  local a_pass="${ADMIN_PASSWORD:-}"
  local version="${CORE_VERSION:-}"
  [[ -n "$a_pass" ]] || a_pass=$(get_ct_env "$ct" STORED_ADMIN_PASSWORD || true)
  [[ -n "$version" ]] || version=$(get_ct_env "$ct" STORED_VERSION || true)
  local storage_info="${CT_STORAGE:-}"
  if [[ -z "$storage_info" ]]; then
    storage_info=$(pct config "$ct" 2>/dev/null | awk -F': ' '/^rootfs/ {split($2, a, ":"); print a[1]; exit}' || true)
  fi

  printf '\n'
  echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  ok "${APP_TITLE} ${version:+$version }ist bereit."
  echo -e "${GREEN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  printf '  Frontend   : %shttp://%s:%s/%s\n' "${GREEN}" "$ip" "$port" "$NC"
  printf '  Backend    : %shttp://%s:%s/typo3/%s\n' "${GREEN}" "$ip" "$port" "$NC"
  printf '  Hostname   : %s\n' "$CT_HOSTNAME"
  printf '  CTID       : %s\n' "$ct"
  printf '  Ressourcen : %s vCPU, %s MB RAM, %s GB Disk' "$CT_CORES" "$CT_MEMORY" "$CT_DISK"
  [[ -n "$storage_info" ]] && printf ' (%s)' "$storage_info"
  printf '\n'
  printf '  Update     : %s --id %s --update\n' "$ONE_LINER" "$ct"
  printf '  Konsole    : pct enter %s\n' "$ct"

  # Zugangsdaten als eigener, unübersehbarer Block ganz am Ende
  printf '\n'
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  echo -e "${CYAN}${BOLD}  🔐 ZUGANGSDATEN – direkt anmelden${NC}"
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
  printf '  Login-URL    : %shttp://%s:%s/typo3/%s\n' "${GREEN}" "$ip" "$port" "$NC"
  printf '  Benutzername : %s\n' "$a_user"
  printf '  Passwort     : %s\n' "${a_pass:-<gespeichert>}"
  printf '  Install-Tool : http://%s:%s/typo3/install.php (Passwort = Admin-Passwort)\n' "$ip" "$port"
  local it_status
  if pct exec "$ct" -- test -f /var/www/typo3/var/transient/ENABLE_INSTALL_TOOL >/dev/null 2>&1; then
    it_status="entsperrt (ENABLE_INSTALL_TOOL – sperrt nach Logout/1 h automatisch)"
  else
    it_status="gesperrt – entsperren mit: pct exec ${ct} -- runuser -u www-data -- touch /var/www/typo3/var/transient/ENABLE_INSTALL_TOOL"
  fi
  printf '                 %s\n' "$it_status"
  printf '  Frontend     : http://%s:%s/\n' "$ip" "$port"
  printf '  Datenbank    : %s / %s (Benutzer %s)\n' "${db_name}" "${db_pass:-<gespeichert>}" "$db_user"
  if [[ -n "${CT_PASSWORD:-}" ]]; then
    printf '  Root (CT)    : %s (danach ändern!)\n' "$CT_PASSWORD"
  else
    printf '  Root (CT)    : nur bei Neuinstallation angezeigt\n'
  fi
  printf '  Credentials  : /root/typo3-credentials.txt (im Container, chmod 600)\n'
  echo -e "${CYAN}${BOLD}════════════════════════════════════════════════════════════${NC}"
}

# ── Update ──────────────────────────────────────────────────────────────────
update_script() {
  CURRENT_STAGE="Update"
  if ! pct status "$CT_ID" &>/dev/null; then
    die "Container ${CT_ID} existiert nicht (--id prüfen oder --status)."
  fi
  ensure_ct_running "$CT_ID"
  wait_for_ct_network "$CT_ID" || die "Container ${CT_ID} hat keine IP – Update abgebrochen."
  verify_ct_dns "$CT_ID" || true

  local port="$PORT"
  if ! $PORT_GIVEN; then
    local sp; sp=$(get_ct_env "$CT_ID" STORED_PORT || true)
    [[ -n "$sp" ]] && port="$sp"
  fi
  local stored_user; stored_user=$(get_ct_env "$CT_ID" STORED_ADMIN_USER || true)
  [[ -n "$stored_user" ]] && ADMIN_USER="$stored_user"

  run_inner_setup "$CT_ID" update "$CT_IP_ADDR" "$port"
  PORT="$port"
  verify_installation "$CT_ID" "$CT_IP_ADDR" "$port"
  ok "Update abgeschlossen."
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  if [[ -z "$CT_ID" ]] || ! pct status "$CT_ID" &>/dev/null; then
    die "Kein TYPO3-Container gefunden (--id angeben oder Hostname '${CT_HOSTNAME}' prüfen)."
  fi
  local ip port version admin_user state code
  ip=$(get_ct_ip "$CT_ID")
  CT_IP_ADDR="$ip"
  port=$(get_ct_env "$CT_ID" STORED_PORT || true); port="${port:-$PORT}"
  PORT="$port"
  version=$(get_ct_env "$CT_ID" STORED_VERSION || true)
  admin_user=$(get_ct_env "$CT_ID" STORED_ADMIN_USER || true); admin_user="${admin_user:-admin}"
  ADMIN_USER="$admin_user"
  state=$(pct status "$CT_ID" 2>/dev/null || true)
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${port}/" 2>/dev/null || true)

  header "TYPO3-Status – Container ${CT_ID}"
  echo "  Container : ${state}"
  echo "  IP/Port   : ${ip:-unbekannt}:${port}"
  echo "  Version   : ${version:-unbekannt}"
  echo "  HTTP /     : ${code:-000}"
  for svc in apache2 mariadb; do
    if pct exec "$CT_ID" -- systemctl is-active --quiet "$svc" 2>/dev/null; then
      echo "  ${svc}  : active"
    else
      echo "  ${svc}  : NICHT active"
    fi
  done
  if [[ -n "$ip" ]]; then
    echo "  Frontend  : http://${ip}:${port}/"
    echo "  Backend   : http://${ip}:${port}/typo3/"
  fi
  summary
}

# ── Deinstallation ──────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Deinstallation"
  if [[ -z "$CT_ID" ]] || ! pct status "$CT_ID" &>/dev/null; then
    die "Kein TYPO3-Container gefunden (--id angeben)."
  fi
  if ! $ASSUME_YES; then
    if ! ask_yes_no "Container ${CT_ID} (${CT_HOSTNAME}) inkl. aller Daten wirklich löschen?" n; then
      info "Abgebrochen – nichts gelöscht."
      exit 0
    fi
  fi
  info "Stoppe und lösche Container ${CT_ID} ..."
  pct stop "$CT_ID" >/dev/null 2>&1 || true
  pct destroy "$CT_ID" --purge
  ok "Container ${CT_ID} wurde gelöscht."
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
  local prompt="$1" default="$2" __var="$3" answer=""
  if $ASSUME_YES; then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer
  else
    read -erp "${prompt}: " answer
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
  local prompt="$1" default="${2:-n}" answer=""
  if $ASSUME_YES; then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer
  answer="${answer:-$default}"
  [[ "$answer" =~ ^[jJyY]$ ]]
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  require_root

  case "$MODE" in
    update)
      CT_ID=$(resolve_ct_id)
      [[ -n "$CT_ID" ]] || die "Kein TYPO3-Container gefunden. Bitte --id <CTID> angeben."
      update_script
      summary
      exit 0
      ;;
    status)
      CT_ID=$(resolve_ct_id)
      status_script
      exit 0
      ;;
    uninstall)
      CT_ID=$(resolve_ct_id)
      uninstall_script
      exit 0
      ;;
  esac

  # ── Installationsmodus ────────────────────────────────────────────────────
  if [[ -z "$CT_ID" ]]; then
    local existing
    existing=$(find_ct_id_by_hostname || true)
    if [[ -n "$existing" ]]; then
      if $FORCE; then
        warn "--force: bestehender Container ${existing} (${CT_HOSTNAME}) wird gelöscht (Datenverlust!)"
        pct stop "$existing" >/dev/null 2>&1 || true
        pct destroy "$existing" --purge
        CT_ID="$existing"
      else
        warn "Bestehender Container ${existing} mit Hostname '${CT_HOSTNAME}' gefunden."
        if ask_yes_no "Update von ${APP_TITLE} in ${existing} durchführen?" y; then
          CT_ID="$existing"
          update_script
          summary
          exit 0
        fi
        info "Kein Update gewünscht – beende."
        exit 0
      fi
    else
      CT_ID=$(find_free_id)
    fi
  fi

  if pct status "$CT_ID" &>/dev/null || qm status "$CT_ID" &>/dev/null; then
    if $FORCE && pct status "$CT_ID" &>/dev/null; then
      if [[ "$(pct config "$CT_ID" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2}')" != "$CT_HOSTNAME" ]]; then
        die "ID ${CT_ID} gehört nicht zu einem '${CT_HOSTNAME}'-Container – --force verweigert."
      fi
      warn "--force: bestehender Container ${CT_ID} wird gelöscht (Datenverlust!)"
      pct stop "$CT_ID" >/dev/null 2>&1 || true
      pct destroy "$CT_ID" --purge
    elif pct status "$CT_ID" &>/dev/null && ask_yes_no "Container ${CT_ID} existiert bereits – Update von ${APP_TITLE} durchführen?" y; then
      update_script
      summary
      exit 0
    else
      die "ID ${CT_ID} ist bereits belegt. Andere --id wählen oder --update nutzen."
    fi
  fi
  validate_ctid_free "$CT_ID" || exit 1

  # Interaktive Abfragen nur für die Neuinstallation
  if ! $ASSUME_YES; then
    local input
    ask "Container-ID" "$CT_ID" input
    while ! validate_ctid_free "$input"; do
      ask "Container-ID" "$CT_ID" input
    done
    CT_ID="$input"
    ask "CPU-Kerne" "$CT_CORES" CT_CORES
    ask "RAM in MB" "$CT_MEMORY" CT_MEMORY
    ask "Disk in GB" "$CT_DISK" CT_DISK
    if ask_yes_no "Statische IP statt DHCP verwenden?" n; then
      ask "IP/CIDR (z. B. 10.120.1.50/24)" "" CT_IP
      ask "Gateway (z. B. 10.120.1.1)" "$CT_GATEWAY" CT_GATEWAY
    fi
    ask "Root-Passwort des Containers (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  fi

  validate_config
  validate_ctid_free "$CT_ID" || exit 1

  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_pass 16)
  [[ -n "$ADMIN_PASSWORD" ]] || ADMIN_PASSWORD="$(gen_pass 8)Aa1!$(gen_pass 8)"
  [[ -n "$DB_PASSWORD" ]] || DB_PASSWORD=$(gen_pass 24)

  select_storage
  select_template
  create_container
  verify_ct_started "$CT_ID"
  wait_for_ct_network "$CT_ID" || die "Container ${CT_ID} hat keine IP erhalten."
  verify_ct_dns "$CT_ID" || true

  if [[ -z "$SITE_URL" ]]; then
    SITE_URL="http://${CT_IP_ADDR}:${PORT}/"
  fi

  run_inner_setup "$CT_ID" install "$CT_IP_ADDR" "$PORT"
  verify_installation "$CT_ID" "$CT_IP_ADDR" "$PORT"
  summary
}

main "$@"
