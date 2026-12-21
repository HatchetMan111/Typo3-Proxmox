#!/usr/bin/env bash
# =============================================================================
#  TYPO3-Proxmox – Mock-Harness
#  Testet install/typo3.sh end-to-end gegen gemockte Proxmox-Befehle (Fakebin).
#  - unshare -rm mappt den Harness-User auf root (EUID-Prüfung des Scripts)
#  - pct/pvesh/pveam/pvesm/qm/curl/openssl/uname/sleep sind Mocks
#  - env -i verhindert Phils Profil-grep-Funktion
#  Usage: bash harness/run.sh   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/typo3.sh"
FAKEBIN="$HERE/bin"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }

WORK=$(mktemp -d /tmp/typo3-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
cleanup() {
  if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $WORK)"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

PASS=0; FAIL=0; FAILED_CASES=()
ok_case() { PASS=$((PASS + 1)); echo "  ✔ $1"; }
fail_case() { FAIL=$((FAIL + 1)); FAILED_CASES+=("$1"); echo "  ✘ $1${2:+ – $2}"; }
section() { echo; echo "▶ $*"; }

assert_eq() { # actual expected label
  if [[ "$1" == "$2" ]]; then ok_case "$3"; else fail_case "$3" "erwartet '$2', erhalten '$1'"; fi
}
assert_contains() { # haystack needle label
  if grep -qF -- "$2" <<< "$1"; then ok_case "$3"; else fail_case "$3" "enthält nicht: $2"; fi
}
assert_not_contains() {
  if grep -qF -- "$2" <<< "$1"; then fail_case "$3" "enthält unerwartet: $2"; else ok_case "$3"; fi
}
assert_file_contains() { # file needle label
  if [[ -f "$1" ]] && grep -qF -- "$2" "$1"; then ok_case "$3"; else fail_case "$3" "Datei $1 enthält nicht: $2"; fi
}

new_state() { # name
  local st="$WORK/$1"
  rm -rf "$st"; mkdir -p "$st"
  echo "x86_64" > "$st/uname_m"
  echo "$st"
}

run_installer() { # state args...
  local st="$1"; shift
  OUT=$(unshare -rm env -i \
    PATH="$FAKEBIN:/usr/bin:/bin" \
    HOME=/root TERM=dumb LC_ALL=C \
    HARNESS_STATE="$st" HARNESS_VERSION="14.3.14" \
    bash "$SCRIPT" "$@" 2>&1)
  RC=$?
}

# =============================================================================
section "Statische Prüfungen"
# =============================================================================
if bash -n "$SCRIPT" 2>/tmp/typo3-harness-bashn.err; then ok_case "bash -n Installer"; else fail_case "bash -n Installer" "$(cat /tmp/typo3-harness-bashn.err)"; fi

INNER_EXTRACT="$WORK/inner-extracted.sh"
awk "/<<'INNEREOF'/{f=1;next} /^INNEREOF\$/{f=0} f" "$SCRIPT" > "$INNER_EXTRACT"
if [[ -s "$INNER_EXTRACT" ]] && bash -n "$INNER_EXTRACT" 2>/tmp/typo3-harness-bashn2.err; then
  ok_case "bash -n In-Container-Script (extrahiert)"
else
  fail_case "bash -n In-Container-Script (extrahiert)" "$(cat /tmp/typo3-harness-bashn2.err 2>/dev/null)"
fi

if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning "$SCRIPT" >/tmp/typo3-sc.out 2>&1; then ok_case "shellcheck Installer (-S warning)"; else fail_case "shellcheck Installer" "$(head -n 6 /tmp/typo3-sc.out | tr '\n' ' ')"; fi
  if shellcheck -S warning "$INNER_EXTRACT" >/tmp/typo3-sc2.out 2>&1; then ok_case "shellcheck In-Container-Script"; else fail_case "shellcheck In-Container-Script" "$(head -n 6 /tmp/typo3-sc2.out | tr '\n' ' ')"; fi
fi

assert_file_contains "$INNER_EXTRACT" 'typo3/cms-base-distribution' "Inner: Composer-Base-Distribution"
assert_file_contains "$INNER_EXTRACT" './vendor/bin/typo3 setup --no-interaction --force' "Inner: nicht-interaktives TYPO3-Setup"
assert_file_contains "$INNER_EXTRACT" '--driver=mysqli' "Inner: DB-Treiber mysqli"
assert_file_contains "$INNER_EXTRACT" '--server-type=apache' "Inner: Server-Typ apache"
assert_file_contains "$INNER_EXTRACT" '--create-site="$SITE_URL"' "Inner: Basis-Site wird erzeugt"
assert_file_contains "$INNER_EXTRACT" '--admin-username="$ADMIN_USER"' "Inner: Admin-Benutzer"
assert_file_contains "$INNER_EXTRACT" 'libapache2-mod-php' "Inner: Apache-PHP-Modul"
assert_file_contains "$INNER_EXTRACT" 'mariadb-server' "Inner: MariaDB"
assert_file_contains "$INNER_EXTRACT" 'imagemagick' "Inner: ImageMagick"
assert_file_contains "$INNER_EXTRACT" 'AllowOverride All' "Inner: Apache AllowOverride"
assert_file_contains "$INNER_EXTRACT" 'a2enmod rewrite' "Inner: mod_rewrite"
assert_file_contains "$INNER_EXTRACT" 'Listen ${PORT}' "Inner: Apache-Port aus PORT"
assert_file_contains "$INNER_EXTRACT" 'composer update --no-dev' "Inner: Update per Composer"
assert_file_contains "$INNER_EXTRACT" 'cache:flush' "Inner: Cache-Flush nach Update"
assert_file_contains "$INNER_EXTRACT" 'APT::Sandbox::User=root' "Inner: apt-Sandbox-Fallback"
assert_file_contains "$INNER_EXTRACT" 'chmod 640 "$APP_DIR/config/system/settings.php"' "Inner: settings.php nur für www-data lesbar"
assert_file_contains "$INNER_EXTRACT" 'page.meta.viewport = width=device-width, initial-scale=1' "Inner: Viewport-Meta für mobile Default-Site"
assert_file_contains "$INNER_EXTRACT" 'ENABLE_INSTALL_TOOL' "Inner: Install-Tool nach Setup entsperrt"
assert_file_contains "$INNER_EXTRACT" '/etc/typo3/install.env' "Inner: install.env"
assert_file_contains "$INNER_EXTRACT" '/root/typo3-credentials.txt' "Inner: Credentials-Datei"

# --help über bash -c (beide $0-Varianten)
HELP1=$(env -i PATH="$FAKEBIN:/usr/bin:/bin" bash -c "$(cat "$SCRIPT")" --help 2>&1); RC1=$?
assert_eq "$RC1" "0" "--help via bash -c (direkt) → Exit 0"
assert_contains "$HELP1" "TYPO3 CMS – Proxmox-Installer" "--help zeigt Titel"
assert_contains "$HELP1" "--admin-password" "--help zeigt --admin-password"
HELP2=$(env -i PATH="$FAKEBIN:/usr/bin:/bin" bash -c "$(cat "$SCRIPT")" -- --help 2>&1); RC2=$?
assert_eq "$RC2" "0" "--help via bash -c '-- --help' → Exit 0"

# =============================================================================
section "Argument-/Eingabe-Validierung"
# =============================================================================
st=$(new_state val)
run_installer "$st" --gibtsnicht; assert_eq "$RC" "1" "Unbekannte Option → Exit 1"; assert_contains "$OUT" "Unbekannte Option" "Unbekannte Option wird gemeldet"
run_installer "$st" --non-interactive --port 70000; assert_eq "$RC" "1" "Port 70000 → Exit 1"; assert_contains "$OUT" "Ungültiger Port" "Port-Fehlermeldung"
run_installer "$st" --non-interactive --disk 4; assert_eq "$RC" "1" "Disk 4 GB → Exit 1"; assert_contains "$OUT" "Ungültige Disk-Größe" "Disk-Fehlermeldung"
run_installer "$st" --non-interactive --hostname "Bad_Name"; assert_eq "$RC" "1" "Ungültiger Hostname → Exit 1"
run_installer "$st" --non-interactive --cores 0; assert_eq "$RC" "1" "Cores 0 → Exit 1"
run_installer "$st" --non-interactive --memory 128; assert_eq "$RC" "1" "RAM 128 MB → Exit 1"
run_installer "$st" --non-interactive --admin-password short; assert_eq "$RC" "1" "Zu kurzes Admin-Passwort → Exit 1"
run_installer "$st" --non-interactive --admin-password 'NurBuchstaben'; assert_eq "$RC" "1" "Admin-Passwort ohne Ziffer/Sonderzeichen → Exit 1"
assert_contains "$OUT" "TYPO3-Passwortrichtlinie" "Passwortrichtlinien-Fehlermeldung"
run_installer "$st" --non-interactive --gateway 10.0.0.1; assert_eq "$RC" "1" "Gateway ohne statische IP → Exit 1"
run_installer "$st" --non-interactive --ip 999.1.1.1/24; assert_eq "$RC" "1" "Ungültige CIDR → Exit 1"
run_installer "$st" --non-interactive --db-password "bad'pw123"; assert_eq "$RC" "1" "DB-Passwort mit Quote → Exit 1"

# =============================================================================
section "Installation (Default, ProxSmartHome-Storage-Fallback auf local)"
# =============================================================================
st=$(new_state install)
echo "150" > "$st/nextid"
run_installer "$st" --non-interactive --id 150
assert_eq "$RC" "0" "Install Default → Exit 0"
assert_contains "$OUT" "ist bereit." "Summary: Erfolgsmeldung"
assert_contains "$OUT" "http://10.0.0.77:8080/" "Summary: Frontend-URL"
assert_contains "$OUT" "http://10.0.0.77:8080/typo3/" "Summary: Backend-URL"
assert_contains "$OUT" "ZUGANGSDATEN" "Summary: hervorgehobener Zugangsdaten-Block am Ende"
assert_contains "$OUT" "Login-URL    : http://10.0.0.77:8080/typo3/" "Summary: Login-URL im Zugangsdaten-Block"
assert_contains "$OUT" "Benutzername : admin" "Summary: Benutzername im Zugangsdaten-Block"
assert_contains "$OUT" "Passwort     : HarnessPAa1!HarnessP" "Summary: generiertes Admin-Passwort (20 Zeichen, TYPO3-Policy)"
assert_contains "$OUT" "Root (CT)    : HarnessPassAbcd" "Summary: Root-Passwort im Zugangsdaten-Block"
assert_contains "$OUT" "entsperrt (ENABLE_INSTALL_TOOL" "Summary: Install-Tool als entsperrt gemeldet"
assert_contains "$OUT" "CTID       : 150" "Summary: CTID 150"
last_block=$(printf '%s\n' "$OUT" | tail -n 14)
assert_contains "$last_block" "ZUGANGSDATEN" "Zugangsdaten-Block steht am Ende der Ausgabe"

assert_file_contains "$st/ct_create_args" "id=150" "pct create: ID 150"
assert_file_contains "$st/ct_create_args" "template=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "Template: Debian 13 amd64"
assert_file_contains "$st/ct_create_args" "hostname=typo3" "pct create: hostname typo3"
assert_file_contains "$st/ct_create_args" "unprivileged=1" "pct create: unprivileged 1"
assert_file_contains "$st/ct_create_args" "features=nesting=1,keyctl=1" "pct create: nesting/keyctl"
assert_file_contains "$st/ct_create_args" "onboot=1" "pct create: onboot 1"
assert_file_contains "$st/ct_create_args" "rootfs=local:10" "pct create: Storage local:10 (Thin-Reserve-Regel)"
assert_file_contains "$st/ct_create_args" "net0=name=eth0,bridge=vmbr0,ip=dhcp" "pct create: DHCP-Netz"
assert_file_contains "$st/ct_create_args" "password=HarnessPassAbcd" "pct create: Root-Passwort (16 Zeichen)"
assert_file_contains "$st/ct_create_args" "cores=2" "pct create: 2 vCPU"
assert_file_contains "$st/ct_create_args" "memory=2048" "pct create: 2048 MB RAM"
assert_file_contains "$st/ct_create_args" "swap=1024" "pct create: 1024 MB Swap"
assert_file_contains "$st/ct_create_args" "start=1" "pct create: Direktstart"

assert_file_contains "$st/inner_env.log" "TYPO3_MODE=install" "Inner-Env: Modus install"
assert_file_contains "$st/inner_env.log" "TYPO3_PORT=8080" "Inner-Env: Port 8080"
assert_file_contains "$st/inner_env.log" "TYPO3_SITE_URL=http://10.0.0.77:8080/" "Inner-Env: automatische Site-URL"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_USER=admin" "Inner-Env: Admin admin"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_PASSWORD=HarnessPAa1!HarnessP" "Inner-Env: Admin-Passwort (20 Zeichen, Policy-konform)"
assert_file_contains "$st/inner_env.log" "TYPO3_DB_PASSWORD=HarnessPassAbcdefghijklm" "Inner-Env: DB-Passwort (24 Zeichen)"
assert_file_contains "$st/inner_env.log" "TYPO3_CONSTRAINT=^14.3" "Inner-Env: Constraint ^14.3"
assert_file_contains "$st/inner_env.log" "TYPO3_DB_NAME=typo3" "Inner-Env: DB-Name typo3"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_EMAIL=admin@typo3.local" "Inner-Env: Admin-E-Mail"

assert_file_contains "$st/install_env" "STORED_PORT='8080'" "install.env: Port gespeichert"
assert_file_contains "$st/install_env" "STORED_ADMIN_PASSWORD='HarnessPAa1!HarnessP'" "install.env: Admin-PW gespeichert"
assert_file_contains "$st/install_env" "STORED_DB_PASSWORD='HarnessPassAbcdefghijklm'" "install.env: DB-PW gespeichert"
assert_file_contains "$st/install_env" "STORED_VERSION='14.3.14'" "install.env: Version gespeichert"
assert_file_contains "$st/pct_exec.log" "systemctl is-active --quiet apache2" "Verifikation: apache2 geprüft"
assert_file_contains "$st/pct_exec.log" "systemctl is-active --quiet mariadb" "Verifikation: mariadb geprüft"
if bash -n "$st/pushed_inner.sh" 2>/dev/null; then ok_case "Gepushtes Inner-Script ist syntaktisch gültig"; else fail_case "Gepushtes Inner-Script syntaktisch"; fi

# =============================================================================
section "Storage-Wahl: Thin-Pool mit genug Reserve wird bevorzugt"
# =============================================================================
st=$(new_state thin)
echo "151" > "$st/nextid"
cat > "$st/pvesm_status" <<'OUT'
Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %
local             dir     active        50000000        40000000        10000000   80.00%
local-lvm     lvmthin     active       180000000        20000000       160000000   11.11%
OUT
run_installer "$st" --non-interactive --id 151
assert_eq "$RC" "0" "Install mit freiem Thin-Pool → Exit 0"
assert_file_contains "$st/ct_create_args" "rootfs=local-lvm:10" "Thin-Pool local-lvm wird gewählt"
assert_contains "$OUT" "Thin-Pool" "Hinweis auf Thin-Pool-Wahl"

# =============================================================================
section "Architektur-Filter (arm64 vs. amd64)"
# =============================================================================
st=$(new_state arm)
echo "aarch64" > "$st/uname_m"
echo "152" > "$st/nextid"
cat > "$st/pveam_list" <<'OUT'
local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst 132.48MB
local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst 128.10MB
OUT
run_installer "$st" --non-interactive --id 152
assert_eq "$RC" "0" "Install auf arm64 → Exit 0"
assert_file_contains "$st/ct_create_args" "template=local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst" "arm64-Template gewählt (nicht amd64)"

st=$(new_state arm-mismatch)
echo "aarch64" > "$st/uname_m"
echo "153" > "$st/nextid"
cat > "$st/pveam_list" <<'OUT'
local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst 132.48MB
OUT
cat > "$st/pveam_avail" <<'OUT'
system          debian-13-standard_13.6-1_amd64.tar.zst
OUT
run_installer "$st" --non-interactive --id 153
if [[ "$RC" != "0" ]]; then ok_case "Kein passendes Template → Exit != 0"; else fail_case "Kein passendes Template → Exit != 0"; fi
assert_contains "$OUT" "Architektur arm64" "Meldung nennt fehlende arm64-Templates"
assert_not_contains "$OUT" "pct create" "Kein pct create bei fehlendem Template"

# =============================================================================
section "Custom-Optionen (Port, Ressourcen, Admin, DB, statische IP, Site-URL)"
# =============================================================================
st=$(new_state custom)
echo "154" > "$st/nextid"
echo "10.0.0.88" > "$st/ct_ip"
run_installer "$st" --non-interactive --id 154 --port 8090 --cores 4 --memory 3072 --swap 2048 --disk 12 \
  --hostname cmsbox --admin-user boss --admin-password 'Supersecret123!' --admin-email boss@example.org \
  --project-name "Mein CMS" --db-name typocms --db-user typouser --db-password DbSecret12345 \
  --site-url "http://10.0.0.88:8090/" --ip 10.0.0.88/24 --gateway 10.0.0.1
assert_eq "$RC" "0" "Install mit Custom-Optionen → Exit 0"
assert_file_contains "$st/ct_create_args" "hostname=cmsbox" "Custom: Hostname cmsbox"
assert_file_contains "$st/ct_create_args" "rootfs=local:12" "Custom: Disk 12 GB"
assert_file_contains "$st/ct_create_args" "cores=4" "Custom: 4 vCPU"
assert_file_contains "$st/ct_create_args" "memory=3072" "Custom: 3072 MB RAM"
assert_file_contains "$st/ct_create_args" "swap=2048" "Custom: 2048 MB Swap"
assert_file_contains "$st/ct_create_args" "net0=name=eth0,bridge=vmbr0,ip=10.0.0.88/24,gw=10.0.0.1" "Custom: statische IP + Gateway"
assert_file_contains "$st/inner_env.log" "TYPO3_PORT=8090" "Custom: Port 8090 an Inner"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_USER=boss" "Custom: Admin boss"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_PASSWORD=Supersecret123!" "Custom: Admin-Passwort"
assert_file_contains "$st/inner_env.log" "TYPO3_ADMIN_EMAIL=boss@example.org" "Custom: Admin-E-Mail"
assert_file_contains "$st/inner_env.log" "TYPO3_PROJECT_NAME=Mein CMS" "Custom: Projektname mit Leerzeichen"
assert_file_contains "$st/inner_env.log" "TYPO3_DB_NAME=typocms" "Custom: DB-Name"
assert_file_contains "$st/inner_env.log" "TYPO3_DB_USER=typouser" "Custom: DB-User"
assert_file_contains "$st/inner_env.log" "TYPO3_DB_PASSWORD=DbSecret12345" "Custom: DB-Passwort"
assert_file_contains "$st/inner_env.log" "TYPO3_SITE_URL=http://10.0.0.88:8090/" "Custom: Site-URL"
assert_contains "$OUT" "http://10.0.0.88:8090/" "Summary: Custom-URL"
assert_contains "$OUT" "Login-URL    : http://10.0.0.88:8090/typo3/" "Summary: Custom-Login-URL"
assert_contains "$OUT" "Benutzername : boss" "Summary: Custom-Benutzername"
assert_contains "$OUT" "Passwort     : Supersecret123!" "Summary: Custom-Admin-Passwort"

# =============================================================================
section "Update (Auto-Erkennung per Hostname, Daten/Passwörter bleiben)"
# =============================================================================
echo "14.3.15" > "$st/update_version"
run_installer "$st" --hostname cmsbox --update --non-interactive
assert_eq "$RC" "0" "--update ohne --id (Auto-Erkennung per --hostname) → Exit 0"
if [[ -f "$st/inner-run-update" ]]; then ok_case "Update-Modus im Container ausgeführt"; else fail_case "Update-Modus im Container ausgeführt"; fi
assert_file_contains "$st/inner_env.log" "TYPO3_MODE=update" "Update: Inner-Modus update"
assert_file_contains "$st/inner_env.log" "TYPO3_PORT=8090" "Update: gespeicherter Port 8090 verwendet"
assert_file_contains "$st/install_env" "STORED_VERSION='14.3.15'" "Update: Version in install.env aktualisiert"
assert_file_contains "$st/install_env" "STORED_ADMIN_PASSWORD='Supersecret123!'" "Update: Admin-Passwort erhalten"
assert_file_contains "$st/install_env" "STORED_DB_NAME='typocms'" "Update: DB-Name erhalten"
assert_contains "$OUT" "Login-URL    : http://10.0.0.88:8090/typo3/" "Update-Summary: Login-URL mit Port 8090"
assert_contains "$OUT" "Benutzername : boss" "Update-Summary: Benutzer erhalten"
assert_contains "$OUT" "Passwort     : Supersecret123!" "Update-Summary: Admin-Passwort erhalten"
create_count=$(grep -c "^pct create " "$st/pct.log" || true)
assert_eq "$create_count" "1" "Update legt keinen neuen Container an"

# Update ohne vorhandenen Container
st2=$(new_state update-none)
run_installer "$st2" --update --non-interactive
if [[ "$RC" != "0" ]]; then ok_case "--update ohne Container → Exit != 0"; else fail_case "--update ohne Container → Exit != 0"; fi
assert_contains "$OUT" "Kein TYPO3-Container gefunden" "Update: klare Fehlermeldung"

# =============================================================================
section "Install erkennt bestehenden Container (Non-interactive → Update)"
# =============================================================================
st=$(new_state existing)
mkdir -p "$st"
echo "150 running typo3" > "$st/ct_list"
cp "${WORK}/custom/install_env" "$st/install_env" 2>/dev/null || true
# falls custom-State nicht kopiert werden konnte (Pfad je nach WORK), frisches Env schreiben:
if [[ ! -f "$st/install_env" ]]; then
  cat > "$st/install_env" <<'ENV'
STORED_PORT='8080'
STORED_CONSTRAINT='^14.3'
STORED_ADMIN_USER='admin'
STORED_ADMIN_EMAIL='admin@typo3.local'
STORED_PROJECT_NAME='TYPO3'
STORED_DB_NAME='typo3'
STORED_DB_USER='typo3'
STORED_ADMIN_PASSWORD='HarnessPassAbcdefgh'
STORED_DB_PASSWORD='HarnessPassAbcdefghijklmn'
STORED_SITE_URL='http://10.0.0.77:8080/'
STORED_VERSION='14.3.14'
ENV
fi
run_installer "$st" --non-interactive
assert_eq "$RC" "0" "Bestehender CT + --non-interactive → Update statt Neuanlage"
if [[ -f "$st/inner-run-update" ]]; then ok_case "Bestehender CT: Update-Modus ausgeführt"; else fail_case "Bestehender CT: Update-Modus ausgeführt"; fi
if [[ -f "$st/ct_created" ]]; then fail_case "Kein neuer pct create"; else ok_case "Kein neuer pct create"; fi

# =============================================================================
section "Status / Uninstall / --force"
# =============================================================================
st=$(new_state status)
echo "150 running typo3" > "$st/ct_list"
cat > "$st/install_env" <<'ENV'
STORED_PORT='8085'
STORED_CONSTRAINT='^14.3'
STORED_ADMIN_USER='boss'
STORED_ADMIN_EMAIL='boss@example.org'
STORED_PROJECT_NAME='TYPO3'
STORED_DB_NAME='typo3'
STORED_DB_USER='typo3'
STORED_ADMIN_PASSWORD='StoredPass12345'
STORED_DB_PASSWORD='StoredDbPass12345'
STORED_SITE_URL='http://10.0.0.77:8085/'
STORED_VERSION='14.3.14'
ENV
run_installer "$st" --status --non-interactive
assert_eq "$RC" "0" "--status → Exit 0"
assert_contains "$OUT" "TYPO3-Status – Container 150" "Status: Kopfzeile"
assert_contains "$OUT" "http://10.0.0.77:8085/" "Status: URL mit gespeichertem Port"
assert_contains "$OUT" "14.3.14" "Status: Version"
assert_contains "$OUT" "StoredPass12345" "Status: gespeichertes Admin-Passwort"

# Install-Tool gesperrt → Hinweis + Entsperr-Befehl in der Zusammenfassung
touch "$st/install_tool_locked"
run_installer "$st" --status --non-interactive
assert_eq "$RC" "0" "--status mit gesperrtem Install-Tool → Exit 0"
assert_contains "$OUT" "gesperrt – entsperren mit: pct exec 150 -- runuser -u www-data -- touch /var/www/typo3/var/transient/ENABLE_INSTALL_TOOL" "Status: Entsperr-Befehl bei gesperrtem Install-Tool"

st=$(new_state status-none)
run_installer "$st" --status --non-interactive
if [[ "$RC" != "0" ]]; then ok_case "--status ohne Container → Exit != 0"; else fail_case "--status ohne Container → Exit != 0"; fi

st=$(new_state uninstall)
echo "150 running typo3" > "$st/ct_list"
run_installer "$st" --uninstall --id 150 --yes --non-interactive
assert_eq "$RC" "0" "--uninstall --yes → Exit 0"
assert_file_contains "$st/ct_destroyed_log" "destroyed 150" "Uninstall: pct destroy 150 aufgerufen"
if grep -q "^150 " "$st/ct_list" 2>/dev/null; then fail_case "Uninstall: CT aus Liste entfernt"; else ok_case "Uninstall: CT aus Liste entfernt"; fi

st=$(new_state force-ok)
echo "150 running typo3" > "$st/ct_list"
run_installer "$st" --non-interactive --id 150 --force
assert_eq "$RC" "0" "--force auf eigenen TYPO3-Container → Exit 0"
assert_file_contains "$st/ct_destroyed_log" "destroyed 150" "--force: alter CT gelöscht"
assert_file_contains "$st/ct_create_args" "id=150" "--force: neu angelegt"

st=$(new_state force-foreign)
echo "150 running fremdapp" > "$st/ct_list"
run_installer "$st" --non-interactive --id 150 --force
if [[ "$RC" != "0" ]]; then ok_case "--force auf fremden CT → Exit != 0"; else fail_case "--force auf fremden CT → Exit != 0"; fi
assert_contains "$OUT" "--force verweigert" "--force: Sicherheitsmeldung"
if [[ -f "$st/ct_destroyed_log" ]]; then fail_case "--force fremd: kein destroy"; else ok_case "--force fremd: kein destroy"; fi

# =============================================================================
section "Fehlerpfade / Verifikation"
# =============================================================================
st=$(new_state frontend500)
echo "155" > "$st/nextid"
echo "500" > "$st/frontend_code"
run_installer "$st" --non-interactive --id 155
if [[ "$RC" != "0" ]]; then ok_case "Frontend 500 → Exit != 0"; else fail_case "Frontend 500 → Exit != 0"; fi
assert_contains "$OUT" "Frontend antwortet nicht" "Frontend-Fehler wird gemeldet"
assert_contains "$OUT" "Verifikation fehlgeschlagen" "Verifikations-Fehlerkette"

st=$(new_state svcfail)
echo "156" > "$st/nextid"
echo "apache2" > "$st/fail_service"
run_installer "$st" --non-interactive --id 156
if [[ "$RC" != "0" ]]; then ok_case "Service apache2 inaktiv → Exit != 0"; else fail_case "Service apache2 inaktiv → Exit != 0"; fi
assert_contains "$OUT" "Service apache2 ist NICHT aktiv" "Service-Fehler wird gemeldet"

st=$(new_state innerfail)
echo "157" > "$st/nextid"
touch "$st/fail_inner"
run_installer "$st" --non-interactive --id 157
if [[ "$RC" != "0" ]]; then ok_case "Inner-Setup-Fehler → Exit != 0"; else fail_case "Inner-Setup-Fehler → Exit != 0"; fi
assert_contains "$OUT" "INSTALLATION FEHLGESCHLAGEN" "ERR-Trap zeigt Fehlerkette"
assert_contains "$OUT" "Phase     : App-Installation" "Fehlerkette nennt Phase"

st=$(new_state dnsfix)
echo "158" > "$st/nextid"
echo "1" > "$st/dnsfail"
run_installer "$st" --non-interactive --id 158
assert_eq "$RC" "0" "DNS-Fallback im Container → Install läuft durch"
if [[ -f "$st/dnsfix" ]]; then ok_case "DNS-Fallback wurde geschrieben"; else fail_case "DNS-Fallback wurde geschrieben"; fi

# =============================================================================
echo
echo "════════════════════════════════════════════════════════════"
if (( FAIL == 0 )); then
  echo "✔ Alle ${PASS} Harness-Checks grün."
  exit 0
else
  echo "✘ ${FAIL} Fehler, ${PASS} grün."
  printf '  - %s\n' "${FAILED_CASES[@]}"
  exit 1
fi
