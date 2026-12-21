# 🧩 TYPO3-Proxmox – TYPO3-CMS-Installer für Proxmox VE

Ein-Klick-Installer für [TYPO3 CMS](https://github.com/TYPO3/typo3) auf Proxmox VE –
im Stil der Proxmox VE Community Scripts (eigenständig, **kein** offizielles Community-Script vorhanden).

TYPO3 ist ein professionelles Open-Source-Enterprise-CMS (GPL-2.0-or-later) mit
Seitenbaum, Redaktionsrechten, Workspaces, Formularen, SEO, Dashboard und einem
großen Extension-Ökosystem. Dieser Installer bringt **TYPO3 v14 LTS** per Composer
in einen unprivilegierten LXC-Container – vollständig lokal im eigenen LAN, ohne Cloud-Zwang.

## Der Einzeiler

Auf dem Proxmox-Host als root:

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)"
```

Optionen hängen direkt hinter dem schließenden Anführungszeichen:

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)" -- --id 150 --port 8080
```

Nach der Installation:

| Zugang | URL / Wert |
|---|---|
| Frontend | `http://<CT-IP>:8080/` |
| Backend | `http://<CT-IP>:8080/typo3/` |
| Install-Tool | `http://<CT-IP>:8080/typo3/install.php` (Passwort = Admin-Passwort; nach Neu-Installation 1 h entsperrt, siehe Stolpersteine) |
| Admin-Benutzer | `admin` (System-Maintainer), Passwort wird generiert |
| Zugangsdaten | `/root/typo3-credentials.txt` im Container (chmod 600); `--status` zeigt sie an |

**Am Ende der Installation** erscheint als letzter, hervorgehobener Block **🔐 ZUGANGSDATEN – direkt anmelden** mit Login-URL, Benutzername, Passwort, Install-Tool, Datenbank und Root-Passwort – so kann sich der Nutzer sofort anmelden:

```
════════════════════════════════════════════════════════════
  🔐 ZUGANGSDATEN – direkt anmelden
════════════════════════════════════════════════════════════
  Login-URL    : http://<CT-IP>:8080/typo3/
  Benutzername : admin
  Passwort     : <generiertes Passwort>
  Install-Tool : http://<CT-IP>:8080/typo3/install.php (Passwort = Admin-Passwort)
                 entsperrt (ENABLE_INSTALL_TOOL – sperrt nach Logout/1 h automatisch)
  Frontend     : http://<CT-IP>:8080/
  Datenbank    : typo3 / <DB-Passwort> (Benutzer typo3)
  Root (CT)    : <Root-Passwort> (danach ändern!)
  Credentials  : /root/typo3-credentials.txt (im Container, chmod 600)
════════════════════════════════════════════════════════════
```

## Was das Script tut

1. Prüft Host/Architektur (`amd64`/`arm64`), wählt Storage automatisch (Thin-Pools `lvmthin`/`zfspool`/`btrfs` zuerst, aber nur mit 25 % bzw. min. 5 GB Reserve; sonst `dir`/`lvm` mit genug Platz) und lädt ein passendes Debian-13/12-Template (`pveam`, arch-gefiltert).
2. Legt einen **unprivilegierten LXC** an (`nesting=1,keyctl=1`, `onboot=1`, Root-Passwort, nächste freie CT-ID via `pvesh get /cluster/nextid`).
3. Installiert im Container: Apache 2 + `mod_php`, PHP 8.4 (Debian 13; Fallback 8.2 auf Debian 12), MariaDB, ImageMagick, Composer, Git, unzip und alle TYPO3-PHP-Extensions (`intl`, `gd`, `mbstring`, `xml`, `zip`, `curl`, `mysql`).
4. Lädt **TYPO3 v14 LTS** per `composer create-project typo3/cms-base-distribution:^14.3` (Version mit `--typo3-version` änderbar).
5. Führt das offizielle **nicht-interaktive TYPO3-Setup** aus: Datenbank `typo3` + Benutzer `typo3`, Admin-Benutzer (System-Maintainer), Basis-Site inkl. Startseite (`Welcome to your default website`).
6. Konfiguriert Apache auf Port `8080` (`DocumentRoot /var/www/typo3/public`, `AllowOverride All`, `mod_rewrite`), setzt PHP-Empfehlungen (`memory_limit=512M`, Upload 64 MB) und ergänzt ein Viewport-Meta im generierten Site-TypoScript (mobile Darstellung).
7. Härtet Dateirechte (`settings.php` 640, `install.env`/`typo3-credentials.txt` 600) und startet Apache + MariaDB.
8. Verifiziert: Services `active`, Frontend HTTP 200 mit TYPO3-Inhalt, Backend-Login-Seite HTTP 200, Datenbank/Admin/Site vorhanden. Bei Fehler: vollständige Fehlerkette inkl. `systemctl status`, `journalctl` und TYPO3-Logs.

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Test/Einzelredakteur (Default) | 2 | 2048 MB | 10 GB |
| Mehrere Redakteure / Extensions | 2–4 | 4096 MB | 16–20 GB |
| Produktiv / viele Extensions & Medien | 4 | 8192 MB | 24 GB+ |

Default: **2 vCPU, 2048 MB RAM, 1024 MB Swap, 10 GB Disk**. Debian + Apache/PHP + MariaDB + Composer-Pakete belegen ~4–5 GB; Extensions und Uploads wachsen mit der Nutzung. RAM/Disk mit `--memory`, `--disk`, `--cores`, `--swap` anpassen.

## Optionen

```
--id ID              Container-ID (Default: nächste freie via pvesh)
--hostname NAME      Container-Hostname (Default: typo3)
--storage NAME       Storage für rootfs (Default: automatisch – Thin-Pool mit Reserve vor dir)
--rootfs GB, --disk GB  Disk-Größe (Default: 10, min. 8)
--cores N            vCPUs (Default: 2)
--memory MB          RAM (Default: 2048)
--swap MB            Swap (Default: 1024)
--bridge BR          Netzwerk-Bridge (Default: vmbr0)
--ip CIDR            Statt DHCP, z. B. 10.120.1.50/24 (+ --gateway 10.120.1.1)
--gateway GW         Gateway für statische IP
--password PW        Root-Passwort des Containers (Default: generiert)
--port PORT          Web-Port in Apache (Default: 8080)
--admin-user NAME    TYPO3-Admin-Benutzer (Default: admin)
--admin-password PW  TYPO3-Admin-Passwort (Default: generiert;
                     muss TYPO3-Policy erfüllen: min. 8, Groß/Klein/Ziffer/Sonderzeichen)
--admin-email MAIL   E-Mail des Admin-Benutzers (Default: admin@typo3.local)
--project-name NAME  TYPO3-Projektname (Default: TYPO3)
--site-url URL       Basis-URL der Site (Default: http://<CT-IP>:<PORT>/)
--db-name NAME       Datenbankname (Default: typo3)
--db-user NAME       Datenbankbenutzer (Default: typo3)
--db-password PW     Datenbankpasswort (Default: generiert)
--typo3-version V    Composer-Constraint der Base-Distribution (Default: ^14.3 = v14 LTS)
--yes / -y / --non-interactive  Rückfragen überspringen
--update             TYPO3 im bestehenden Container per Composer aktualisieren
                     (CT wird per Hostname gefunden oder mit --id angegeben; Daten bleiben erhalten)
--status             Status, URL, Version und Zugangsdaten anzeigen
--uninstall          Container stoppen und löschen (fragt nach, außer --yes)
--force              Vorhandenen TYPO3-Container ersetzen (löscht ALLE Daten; fremde Hostnames werden verweigert)
--debug              Vollständiges bash -x-Trace
```

Env-Variablen für Automatisierung: `TYPO3_CT_ID`/`CTID`, `TYPO3_PORT`, `TYPO3_ADMIN_PASSWORD`, `TYPO3_DB_PASSWORD`, `TYPO3_ROOT_PASSWORD`, `TYPO3_MEMORY`/`RAM`, `TYPO3_CORES`/`CPU`, `TYPO3_DISK`/`DISK`, `TYPO3_STORAGE`/`STORAGE`, `TYPO3_IP`/`STATIC_IP`, `TYPO3_GATEWAY`/`GATEWAY`.

## Update, Status, Deinstallation

```bash
# Update (Composer-Update im Container, Config/DB/Dateien bleiben erhalten)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)" -- --id 104 --update

# Status + Zugangsdaten
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)" -- --status --id 104

# Entfernen (fragt nach; mit --yes ohne Rückfrage)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)" -- --uninstall --id 104
```

`--update` führt `composer update --no-dev` innerhalb der bestehenden Constraints aus (Default `^14.3`), leert den TYPO3-Cache und startet Apache neu. Bei Minor-/Major-Upgrades ggf. im Backend unter **Administration → Upgrade** die Upgrade-Wizards ausführen (oder `vendor/bin/typo3 upgrade:run`).

## Sicherheit & Betrieb

- **Vorher Backup/Snapshot** der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen.
- Die Web-UI läuft standardmäßig per **HTTP im LAN** (Port 8080). Für Zugriff von außen Reverse-Proxy mit HTTPS davorschalten oder VPN nutzen; keine pauschale Portfreigabe ins Internet.
- Generierte Passwörter werden einmal in der Zusammenfassung angezeigt; Root- und Admin-Passwort danach ändern. `settings.php` (640), `/etc/typo3/install.env` (600) und `/root/typo3-credentials.txt` (600) sind nur für root bzw. www-data lesbar.
- MariaDB lauscht nur lokal im Container; Apache läuft als `www-data`, nicht als root.
- Kein Mailversand konfiguriert (TYPO3 nutzt `sendmail`/localhost); für Passwort-Reset/Formularmails SMTP in TYPO3 konfigurieren.
- Container ist unprivilegiert (`unprivileged: 1`) mit `nesting=1,keyctl=1`.

## Bekannte Stolpersteine

| Thema | Hinweis |
|---|---|
| **DHCP-IP & Site-Base** | Die Basis-Site wird beim Setup auf `http://<CT-IP>:8080/` gesetzt. Ändert sich die DHCP-Lease, in `config/sites/main/config.yaml` unter `base:` anpassen (oder statische IP via `--ip/--gateway` bzw. DHCP-Reservierung nutzen). Alternativ beim Installieren `--site-url https://cms.example.local/` setzen. |
| **Passwortrichtlinie** | TYPO3 verlangt min. 8 Zeichen mit Groß-/Kleinbuchstabe, Ziffer und Sonderzeichen. Ein eigenes `--admin-password` wird vorab dagegen geprüft; das generierte erfüllt die Policy. |
| **Storage-Reserve** | Thin-Pools werden nur gewählt, wenn nach der Disk mind. 25 % (min. 5 GB) frei bleiben. Sonst fällt das Script auf `dir`/`lvm` zurück (z. B. `local`). |
| **Architektur** | Templates werden nach `uname -m` gefiltert (`amd64`/`arm64`); fehlt passendes Template, bricht das Script vor `pct create` ab. |
| **Mobile/Backend-Login** | Frontend erhält ein Viewport-Meta (keine 980-px-Skalierung, kein horizontales Scrollen bei 320–430 px). Das TYPO3-Backend ist Upstream und nutzt im Login 12-px-Inputs – iOS Safari kann dort beim Fokussieren hineinzoomen. |
| **Composer-Updates** | `--update` ändert die `composer.json` nicht; Constraints kommen aus der Base-Distribution (`^14.3`). Für eine neue Major-Version `--typo3-version` bei Neuinstallation setzen oder `composer require typo3/cms-*` im Container anpassen. |
| **Install-Tool gesperrt** | TYPO3 sperrt das Install-Tool nach dem Setup („The Install Tool is locked“). Der Installer legt bei Neuinstallation `var/transient/ENABLE_INSTALL_TOOL` an (Passwort = Admin-Passwort); TYPO3 entfernt die Datei nach Logout bzw. nach 1 h automatisch. Manuell entsperren: `pct exec <CTID> -- runuser -u www-data -- touch /var/www/typo3/var/transient/ENABLE_INSTALL_TOOL`. |
| **Ressourcen** | Unter 2 GB RAM kann Composer bei vielen Extensions speichern; `--memory 4096` verwenden. `COMPOSER_MEMORY_LIMIT=-1` ist im Installer gesetzt. |
| **Zeit/DNS** | Installer setzt `Europe/Berlin`, schreibt Host-DNS + `1.1.1.1`/`9.9.9.9` in den Container (gegen DHCP-Überschreiben) und enthält den `_apt`-DNS-Sandbox-Fallback. |

## Live-Test-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-21, ProxSmartHome 10.120.1.11):**

- Getesteter Commit: `76e028f` – veröffentlichter Raw-One-Liner `https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh` lieferte **HTTP 200**; SHA-256 `0545097d46f5863d1c2540db553fbfebca7c2a87b599b61ba38f10e9cc5838db` (identisch mit lokaler Datei)
- **Frischer Install über den veröffentlichten One-Liner** (`bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/Typo3-Proxmox/main/install/typo3.sh)" -- --non-interactive --id 104 --force`): **Exit 0**; zuvor auch der Default-Lauf ohne `--id`/`--force` (nächste freie ID, automatische Storage-/Template-Wahl) → **Exit 0**
- **Zugangsdaten-Block am Ende der Installationsausgabe** (`🔐 ZUGANGSDATEN – direkt anmelden`) mit Login-URL, Benutzername, Passwort, Install-Tool, Datenbank und Root-Passwort – Anmeldung mit den angezeigten Daten per Playwright erfolgreich getestet
- CT **104** `typo3` @ **10.120.1.209:8080** (DHCP), unprivileged, `onboot: 1`, `features: nesting=1,keyctl=1`, `rootfs: local:10G` (Thin-Pool-Reserve-Regel)
- TYPO3 **v14.3.14**, PHP **8.4.29**, Apache 2 + MariaDB aktiv; `settings.php` = `www-data:www-data 640`, `install.env`/`typo3-credentials.txt` = `root:root 600`; Viewport-Meta in `config/sites/main/setup.typoscript`
- `systemctl is-active apache2 mariadb` = `active`; `GET /` = **200** (`<title>Home</title>`, „Welcome to your default website“); `GET /typo3/` (Login) = **200**
- **Reboot-Test** (`pct reboot 104`): Services wieder `active`, IP unverändert `10.120.1.209`, Frontend/Backend HTTP **200**
- **Update- und Status-Test über den veröffentlichten One-Liner** (exakt wie oben: `-- --id 104 --update` bzw. `-- --status --id 104`): **Exit 0**, Zugangsdaten-Block erscheint erneut, Hashes von `settings.php`/`install.env` unverändert, Seiten/Benutzer erhalten, Frontend/Backend **200**; Update ohne `--id` (Auto-Erkennung per Hostname) ebenfalls **Exit 0**
- **UI/Mobile-Check (Playwright/Chromium, 320/360/375/390/414/430 px):** 0 Probleme – kein horizontales Scrollen, `scrollX = 0`, Frontend mit Viewport-Meta (`vw = Gerätebreite`); Hinweis: TYPO3-Backend-Login-Inputs 12 px (Upstream-CSS)
- **Install-Tool:** Nach Neuinstallation legt der Installer `var/transient/ENABLE_INSTALL_TOOL` an (TYPO3 sperrt das Tool sonst sofort). `GET /typo3/install.php` → 302 auf `/?__typo3_install` = „Install Tool on site TYPO3“; Login mit Admin-Passwort erfolgreich (Maintenance/Settings/Upgrade sichtbar). `--status` über den veröffentlichten One-Liner meldet `entsperrt (ENABLE_INSTALL_TOOL – sperrt nach Logout/1 h automatisch)`
- **Echter Login-Test Backend:** `admin` + angezeigtes Passwort → Weiterleitung auf `/typo3/module/dashboard` (`Dashboard · TYPO3 [TYPO3 CMS 14.3.14]`), Login-Formular verschwunden
- **Mock-Harness:** `bash harness/run.sh` → **155/155 Checks grün** (inkl. Zugangsdaten-Block am Ausgabeende, Install-Tool-Entsperrung/Status, Storage-/Arch-Wahl, Update, Status, Uninstall, `--force`, DNS-, Service- und Inner-Fehlerpfade)
