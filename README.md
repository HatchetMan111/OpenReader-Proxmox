# 📄🔊 OpenReader – Proxmox VE Installer

Ein-Klick-Installer (LXC, Community-Scripts-Stil) für **[OpenReader](https://github.com/richardr1126/openreader)** (MIT) – einen selbstgehosteten Read-along-Dokumentenleser mit Text-to-Speech für **EPUB, PDF, TXT, MD und DOCX**: synchrones Wort-Highlighting, Audiobook-Export (M4B/MP3), eigenes Bibliotheks-Management, MCP-Server und REST-API.

Die App läuft als offizieller **Docker-Compose-Slim-Stack** aus zwei Containern: `ghcr.io/richardr1126/openreader:<release>` (Next.js 16 mit eingebettetem Compute-Worker, NATS JetStream, SeaweedFS-S3, SQLite, ffmpeg, LibreOffice, Ports **3003** UI + **8081** Playback-Audio) und `ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4` (lokale Kokoro-Stimmen auf CPU, ohne API-Key). Der Installer legt einen unprivilegierten Debian-13-LXC an, installiert Docker CE, schreibt Compose-Datei und `.env`, startet alles über eine systemd-Unit und prüft Web-UI, Worker und Admin-Login.

![Vorschaubild der Web-UI von OpenReader](docs/preview.png)

<details>
<summary>Mobile Ansicht (390 × 844)</summary>

![Mobile Ansicht von OpenReader](docs/preview-mobile.png)

</details>

## ✨ Was OpenReader kann

- **Fünf Formate**: EPUB, PDF (Layout-Erkennung mit PP-DocLayoutV3/ONNX), TXT, MD und DOCX (im Container per LibreOffice konvertiert), mit Cover-Vorschauen in der Bibliothek.
- **Synchrones Vorlesen**: beginnt mit der Wiedergabe, sobald das erste Segment fertig ist, generiert im Hintergrund weiter und cached Audio dauerhaft; Wort-Highlighting aus Kokoro-Phonemdauern bzw. Whisper-Alignment.
- **Multi-Provider-TTS**: Kokoro lokal auf CPU (vorkonfiguriert), weitere selbstgehostete OpenAI-kompatible Server oder Cloud-Provider (OpenAI, Replicate, Google AI Studio, Fish Audio, OpenRouter) und Stimmklone.
- **Audiobook-Export** als M4B/MP3 aus demselben Playback-Cache.
- **Bibliothek & Komfort**: Regal-/Listenansicht, Ordner, Such-/Buchzeichenfunktionen, Lesetypografie, Highlight-Farben, Pausen, eigene Dokument-Einstellungen, Mehrsprachigkeit, Gerätesync.
- **Integration**: eingebauter MCP-Server, versionierte REST-API und OAuth-Client-Registrierung für KI-Assistenten/Apps.
- **Selfhost-Freundlich**: eingebaute Auth (E-Mail/Passwort, optional GitHub/OIDC), automatische Migrationen, SQLite/Postgres, eingebettetes oder externes S3.

## Installation (One-Liner)

Auf dem **Proxmox-VE-Host als root** (Proxmox-Shell oder `sudo -i`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen oder mit `--`):

```bash
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --non-interactive --id 150 --email admin@example.de \
  --ip 192.168.1.50/24 --gateway 192.168.1.1
```

Das Admin-Passwort für Automation per Umgebung setzen (mind. **16 Zeichen** – Pflicht von OpenReader; ohne Angabe wird ein 32-stelliges Passwort generiert und am Ende einmal angezeigt):

```bash
APP_PASSWORD='DeinSicheresPasswort16+' bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --non-interactive --id 150
```

**Was das Script tut:** Community-Check (kein offizielles Script vorhanden) → prüft Storage/Template → legt einen unprivilegierten Debian-13-LXC an (Fallback Debian 12, Hostname `openreader`, `nesting=1,keyctl=1`, `onboot=1`, `nesting`/`keyctl` für Docker) → installiert Docker CE aus dem offiziellen Debian-Repo (`dpkg -s`/`apt-get check` verifiziert) → lädt die Images `ghcr.io/richardr1126/openreader:<Release>` (gepinnt auf das letzte GitHub-Release, Fallback `v5.8.1`) und `ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4` → schreibt `/opt/openreader/docker-compose.yml` und `/opt/openreader/.env` (`chmod 600`, generiertes `AUTH_SECRET`) → Datenverzeichnis `/opt/openreader/data` → systemd-Unit `openreader.service` (oneshot, `RemainAfterExit`, `docker compose up -d`) → Verifikation: `systemctl is-active`, `GET /` = 200, PWA-Manifest, Worker `GET /health/live` = 200, Login `POST /api/auth/sign-in/email` = 200.

### Ressourcen

| Lastprofil | vCPU | RAM | Disk | Hinweis |
|---|---|---|---|---|
| Standard (empfohlen) | 4 | 4096 MB | 20 GB | Gemessen: Images entpackt ~10,4 GB (OpenReader 2,61 GB + Kokoro-CPU 7,79 GB) + OS/Docker ~1,5 GB; 20 GB lässt ~7–8 GB für Modelle, Dokumente, Audio |
| Knapp | 2 | 3072 MB | 16 GB | Kokoro/ONNX langsamer; nur für wenige kleine Dokumente (12 GB lief im Test auf 99 % voll) |
| Komfort | 4–6 | 6144–8192 MB | 24–32 GB+ | Viele große PDFs, Audiobook-Export, mehrere parallele Nutzer |

Default: **4 vCPU, 4096 MB RAM, 2048 MB Swap, 20 GB Disk**, unprivileged, `onboot: 1`, DHCP auf `vmbr0`, Web-Port **3003**, Worker-Port **8081**. Storage: automatisch (Thin-Pool zuerst, aber nur mit 25 %/min. 5 GB Reserve; sonst `dir`/`lvm` mit genug Platz; sonst Abbruch vor `pct create`). Beide Ports müssen vom Browser aus erreichbar sein (`3003` UI, `8081` Audio-Streams).

### Optionen

| Option | Bedeutung | Default |
|---|---|---|
| `--id ID` | Container-ID | `pvesh get /cluster/nextid` (CT- und VM-IDs beachtet) |
| `--storage NAME` | Storage für rootfs | automatisch (Thin-Pool mit Reserve zuerst) |
| `--template-storage S` | Template-Storage | `local` |
| `--disk GB` | Root-Disk (Minimum sinnvoll: 16 GB) | `20` |
| `--cores N` | vCPUs | `4` |
| `--memory MB` | RAM | `4096` |
| `--swap MB` | Swap | `2048` |
| `--bridge BR` | Netzwerk-Bridge | `vmbr0` |
| `--ip CIDR` / `--gateway IP` | statische IP statt DHCP | `dhcp` |
| `--unprivileged` / `--privileged` | Container-Typ | unprivileged |
| `--email ADRESSE` | E-Mail des ersten Administrators | `admin@openreader.local` |
| `--version TAG` | OpenReader-Image-Tag (`v5.8.1`, `5.8.1`, `latest`) | neuestes GitHub-Release |
| `--port PORT` | Web-UI-Port | `3003` |
| `--worker-port PORT` | Compute-Worker / Playback-Audio | `8081` |
| `--update` | Vorhandene Installation aktualisieren | – |
| `--status` | Zustand anzeigen | – |
| `--uninstall [--yes]` | Container inkl. Daten entfernen | – |
| `--force` | Bestehenden eigenen Container löschen und neu installieren | – |
| `--yes`, `--debug`, `--non-interactive`, `--help` | wie bei den anderen Installern | – |

Umgebungsvariablen (für `--non-interactive`/Automation): `CTID CPU RAM DISK SWAP BRIDGE UNPRIV STORAGE TEMPLATE_STORAGE STATIC_IP GATEWAY CT_PASSWORD ADMIN_EMAIL APP_PASSWORD APP_VERSION PORT WORKER_PORT`.

**Root-Passwort des CT:** interaktiv verdeckt abgefragt (leer = generieren, 36 Hex-Zeichen); für Automation `CT_PASSWORD` setzen. **Admin-Passwort:** interaktiv verdeckt mit Wiederholung (mind. 16 Zeichen), per `APP_PASSWORD` oder generiert (32 Hex-Zeichen); wird einmal in der Zusammenfassung angezeigt (und das Root-Passwort, falls vergeben).

## Update / Status / Deinstall

```bash
# Update über denselben veröffentlichten One-Liner (neuestes GitHub-Release, Images neu ziehen; .env/AUTH_SECRET/Daten bleiben erhalten)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --update --id 150

# Update auf eine bestimmte Version pinnen
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --update --id 150 --version v5.8.1

# Status (Container, Service, HTTP, Worker, Version)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --status --id 150

# Entfernen inkl. aller Dokumente/Audio-Daten (vorher Backup/Snapshot!)
bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh)" \
  -- --uninstall --id 150 --yes
```

Beim Update werden `.env` und `docker-compose.yml` als `.bak` gesichert, `AUTH_SECRET`, Admin-Zugang, Provider-Keys und `/opt/openreader/data` bleiben erhalten; `docker compose pull` + Neustart, Datenbank-Migrationen laufen beim Start automatisch. Hat sich die DHCP-IP des Containers geändert, passt `--update` `BASE_URL`, `COMPUTE_WORKER_PUBLIC_URL` und `AUTH_TRUSTED_ORIGINS` automatisch an (nur wenn sie auf eine IPv4 zeigen; eine eigene Domain bleibt unangetastet). Gestoppte Container werden beim Update gestartet.

## Produktiv nutzen – Schritt für Schritt

1. **Vorbereiten & Backup:** Vor dem Eingriff Snapshot/Backup der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen (`vzdump` oder Proxmox-Backup). Der Installer fasst keine fremden Container/VMs an. Genug freien Storage inkl. Reserve prüfen (`pvesm status --content rootdir`).
2. **Installieren:** One-Liner ausführen. Interaktiv werden CT-ID, vCPU, RAM, Disk, unprivileged, ggf. statische IP + Gateway, Root-Passwort, Admin-E-Mail und Admin-Passwort abgefragt. Am Ende die Zusammenfassung mit URL (`http://<CT-IP>:3003/`), Login-Daten und Ports notieren.
3. **Erster Login:** `http://<CT-IP>:3003/` öffnen → **Sign in** mit Admin-E-Mail und Initial-Passwort. Danach **Settings → Account → Passwort ändern** – erst dadurch wird das Admin-Konto aktiv und der **Admin-Tab** erscheint (Upstream-Verhalten; das Initial-Passwort funktioniert danach nicht mehr). Die Bootstrap-Werte in `.env` sind danach inert.
4. **Zugang einschränken:** Standardmäßig ist die Registrierung geschlossen (`signupPolicy: closed`). Weitere Konten in **Settings → Admin → Access** freigeben (Open/Approve) oder in **Users** verwalten. Gast-Sitzungen sind aus.
5. **TTS einrichten:** Kokoro-FastAPI (CPU) ist als Standard-Provider vorkonfiguriert und ohne API-Key nutzbar. Weitere Provider (OpenAI, OpenRouter, Fish Audio, …) unter **Settings → Admin → Shared providers**; gespeicherte Keys werden mit `AUTH_SECRET` verschlüsselt – **`AUTH_SECRET` nie ändern**, sonst sind die Keys unlesbar.
6. **Netzwerk/Firewall/HTTPS:** Ports `3003` (UI) und `8081` (Playback-Audio) im LAN freigeben; `8880` (Kokoro) und `8333` (SeaweedFS) sind absichtlich nicht veröffentlicht. Für Zugriff aus dem Internet oder für HTTPS einen Reverse Proxy (Caddy/nginx/Nginx Proxy Manager) davorsetzen, **beide** URLs auf HTTPS umstellen (`BASE_URL=https://read.example.de`, `COMPUTE_WORKER_PUBLIC_URL=https://audio.example.de`, beide in `AUTH_TRUSTED_ORIGINS` bzw. über `--update`/`.env` + Neustart). Browser blockieren HTTP-Audio auf HTTPS-Seiten (Mixed Content). Für stabilen Login eine **statische IP** (`--ip`) oder feste DNS-Namen verwenden; bei DHCP-Wechsel `--update` laufen lassen. Keine pauschale Freigabe ins Internet.
7. **Konfigurieren & testen:** Ein Dokument hochladen (TXT/EPUB/PDF/DOCX), im Reader öffnen, Wiedergabe starten, Highlighting prüfen, ggf. einen kurzen Audiobook-Export (M4B/MP3) testen. Beim ersten PDF/Whisper-Lauf lädt der Worker Modelle von HuggingFace (Internet nötig, danach lokal gecacht).
8. **Backup & Restore-Test:** Regelmäßig sichern: `/opt/openreader/data` (SQLite-DB, SeaweedFS-Daten, NATS-Streams, Dokumente/Audio) **und** `/opt/openreader/.env` (enthält `AUTH_SECRET`!). Beispiel vom Host aus:
   ```bash
   pct exec 150 -- tar czf - -C /opt/openreader data .env > /root/openreader-backup-$(date +%F).tar.gz
   ```
   Restore nach Neuinstallation/Uninstall: Container anlegen/installieren, Dienste stoppen (`pct exec 150 -- systemctl stop openreader`), Archiv nach `/opt/openreader` entpacken (`chmod 600 .env`), `pct exec 150 -- systemctl start openreader`. Ein Restore-Test gehört einmal in den Betrieb (z. B. in einen Test-CT).
9. **Updates:** Einmalig/monatlich `--update` über den One-Liner; vorher Snapshot/Backup. Danach kurz Login, Lesen und Wiedergabe prüfen. Release Notes: <https://github.com/richardr1126/openreader/releases>.
10. **Monitoring & Reboot:** `--status` prüfen; bei Problemen im CT `systemctl status openreader`, `docker compose -f /opt/openreader/docker-compose.yml ps -a` und `docker compose ... logs --tail 100`. Reboot-Test: `pct reboot 150` → Status muss wieder grün sein (`onboot: 1`). Logs rotieren nicht automatisch im Host; Docker-Logs im CT beobachten (`docker compose logs`).
11. **Sicherheit:** CT unprivileged lassen; Root-Passwort ändern; keine Ports direkt ins Internet; Admin-Konto starkes Passwort; Backups verschlüsselt aufbewahren (sie enthalten `AUTH_SECRET` und Dokumente); nur vertrauenswürdige Dokumente hochladen (PDF/DOCX-Parser), Reverse Proxy mit TLS für nicht-lokalen Zugriff.
12. **Deinstallation:** Vorher Backup sichern, dann `--uninstall --id 150 --yes` oder `pct stop 150 && pct destroy 150 --purge`. Danach `pvesm status` prüfen. Mit dem Container sind alle Daten im CT unwiderruflich weg.

## PWA / Mobile / Offline-Verhalten

- **Mobile & Desktop:** Die Upstream-Web-UI ist responsiv (Bibliothek, Reader, Einstellungen, Login). Der Installer-Check (`harness/ui_check.py`) prüft 320–430 px mobil sowie 768/1024/1280/1440/1920 px Desktop auf horizontales Scrollen, Überläufer, Input-Größen und Touch-Ziele. Gefundene Upstream-Hinweise (z. B. Inputs < 16 px oder Touch-Ziele < 40 px) werden ehrlich als Upstream-Hinweise ausgewiesen, nicht durch Installer-Hacks verdeckt.
- **PWA-Bausteine (Upstream):** Web-Manifest unter `/manifest.json` (`name`, `short_name`, `display: standalone`, Icons 192×192 und 512×512 maskierbar), `apple-touch-icon`, `viewport-fit=cover`. **Kein Service Worker** im Upstream → kein Offline-Cache und kein Chrome-Install-Prompt; unter `http://<CT-IP>:3003` ist das ohnehin kein Secure Context. iOS „Zum Home-Bildschirm“ (Web-Clip) funktioniert mit dem Manifest/Icon. Volle PWA-Installierbarkeit nur mit HTTPS-Reverse-Proxy.
- **Offline-Status: online-only.** Ohne Netz kann die Seite im Browser nicht neu geladen werden (kein Cache; erwartungsgemäß mit Browser-Fehlerseite). Im LAN ohne Internet funktionieren UI und lokales Kokoro-TTS weiter, solange die Images/Modelle bereits geladen sind; **erster** Start, Image-Pulls und Modell-Downloads (PDF-Layout/Whisper von HuggingFace) sowie Cloud-TTS brauchen Internet. Es werden keine Fake-Daten oder Offline-Fassaden eingebaut.

## Bekannte Stolpersteine

- **Erst Admin, dann Passwort ändern:** Der Bootstrap-Admin ist erst nach dem ersten Passwortwechsel in Settings → Account ein vollwertiger Admin (Admin-Tab erscheint). Bis dahin ist nur Lesen/Bibliothek möglich; das Passwort muss mindestens 16 Zeichen lang sein.
- **DHCP-IP-Wechsel:** `BASE_URL` und `COMPUTE_WORKER_PUBLIC_URL` zeigen auf die CT-IP. Bei DHCP-Wechsel Auth-Origin/Audio kaputt → `--update` ausführen (passt IPv4-basierte URLs automatisch an) oder statische IP (`--ip`) verwenden. Bei eigener Domain Änderungen manuell in `/opt/openreader/.env` + `pct exec <id> -- systemctl restart openreader`.
- **Kein Zugriff auf Kokoro/SeaweedFS von außen:** `8880`/`8333` sind nur im Compose-Netz; das ist Absicht (Kokoro hat keine Auth). Für Debug: `pct exec <id> -- docker compose -f /opt/openreader/docker-compose.yml exec kokoro-tts curl -sf http://127.0.0.1:8880/v1/audio/voices`.
- **TTS-Segment-Timeout auf langsamen CPUs:** Der Worker bricht einzelne TTS-Segmente nach 30 s ab (`TtsProviderFailedError: … timed out after 30000ms`). Der Installer setzt deshalb `COMPUTE_TTS_PLAYBACK_SEGMENT_TIMEOUT_MS=180000` in der Compose-Datei; auf sehr ausgelasteten Hosts kann Kokoro trotzdem langsam sein – mehr vCPU oder weniger parallele Last hilft.
- **Speicher/Modelle:** Die Docker-Images belegen entpackt ~10,4 GB (OpenReader 2,61 GB + Kokoro-CPU 7,79 GB). Der erste PDF-/Whisper-Job lädt zusätzlich ONNX-Modelle von HuggingFace nach; ohne Internet schlägt er fehl. Kokoro-CPU ist auf 2 Kernen deutlich langsamer als auf 4. Disk wächst mit Dokumenten/Audiobooks; **20 GB Default, 16 GB Untergrenze** – der Installer warnt bei < 16 GB und wenn nach dem Pull < 2 GB frei sind (`pct resize <ID> rootfs +8G` vergrößert im Betrieb).
- **Storage-Reserve:** Der Installer legt den CT nicht auf einem Thin-Pool an, wenn danach weniger als 25 % (min. 5 GB) frei blieben. Enger Host: `--storage` bewusst wählen + Platz schaffen.
- **Ports:** `8081` muss vom Browser erreichbar sein, sonst bleibt Playback stumm (Worker liefert das Audio). Reverse Proxy muss beide Ports/Domains durchreichen; HTTPS für beide.
- **Update-Schleife:** Wenn das GitHub-Release-Tag noch kein GHCR-Image hat, schlägt `docker compose pull` fehl; `--version` auf den vorherigen Tag setzen.
- **`AUTH_SECRET`:** niemals ändern (Provider-Keys werden damit entschlüsselt); Backups enthalten es.

## Sicherheitshinweis

Vor der Installation ein **Backup/Snapshot** der bestehenden CTs/VMs bzw. der PVE-Konfiguration anlegen. Der Container läuft standardmäßig unprivileged (`nesting=1,keyctl=1` für Docker). Port `8880` (Kokoro, ohne Auth) und `8333` werden nicht nach außen veröffentlicht – nicht manuell nachpublizieren. Für Zugriff über das LAN hinaus TLS über Reverse Proxy verwenden; die Web-UI überträgt Passwörter sonst im Klartext. Kein Blind-`curl | bash`: der One-Liner zeigt auf das geprüfte, öffentliche Repo; Raw-URL und SHA stehen unten.

## Rechtliches

- **Dieses Installer-Repo:** MIT-Lizenz (siehe [`LICENSE`](LICENSE), Copyright 2026 Phil / HatchetMan111). Keine Gewährleistung, Nutzung auf eigene Verantwortung.
- **Upstream [OpenReader](https://github.com/richardr1126/openreader):** MIT-Lizenz (Copyright 2025 Richard Roberson). Der Installer ändert den Upstream-Code nicht; er lädt die offiziellen GHCR-Images und schreibt eine eigene Compose-Konfiguration nach der Upstream-Vorlage (`examples/docker/compose.yml`).
- **Kokoro-FastAPI** ([remsky/Kokoro-FastAPI](https://github.com/remsky/Kokoro-FastAPI)): Apache-2.0; Image `ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4` (vom Upstream-Compose gepinnt).
- **Drittkomponenten in den Images:** Das OpenReader-Image enthält u. a. Node.js/Next.js, SQLite, SeaweedFS (Apache-2.0), NATS (Apache-2.0), LibreOffice (MPL-2.0), ein gepinntes LGPL-FFmpeg (mit `LICENSE.txt`/`SOURCE.txt`), ONNX-Runtime-Modelle (PP-DocLayoutV3, Whisper, Kokoro-82M/Misaki) und die vollständige Drittanbieter-Lizenzliste unter `/licenses` im Image (`THIRD_PARTY_LICENSES/`, `acknowledgements.json`, Lizenztexte). Prüfen mit: `docker run --rm --entrypoint ls ghcr.io/richardr1126/openreader:v5.8.1 /licenses`.
- **Datenschutz:** Der Installer sendet keine Telemetrie. Die App speichert Konten, Dokumente und Audio lokal im CT (`/opt/openreader/data`); die UI lädt Schriftarten lokal (Figtree gebündelt) und enthält eine einwilligungsgesteuerte Vercel-Analytics-Komponente des Upstreams (im Selfhosting ohne Vercel-Endpunkt; im Live-Nachweis geprüft), einen optionalen Changelog-Abruf von `docs.openreader.richardr.dev` (in Admin → Features konfigurierbar) und lädt bei Bedarf ONNX-Modelle von HuggingFace. Cloud-TTS-Provider erhalten den Text erst, wenn du sie konfigurierst. Keine Demo-/Personendaten in Screenshots (fiktiver Demo-Text).
- **Betrieb:** Nur Dokumente verarbeiten, für die du die nötigen Rechte hast. Bei öffentlichem/gewerblichem Betrieb gelten Impressum-, Datenschutz- und ggf. AVV-Pflichten; diese Hinweise sind keine Rechtsberatung.

## Entwicklung & Tests

```bash
bash -n install/openreader.sh
shellcheck -S warning install/openreader.sh harness/run.sh
bash harness/run.sh          # Mock-PVE-Harness: Host- + Inner-Mocks, 293 Assertions
python3 harness/ui_check.py  # Playwright: Mobile/Desktop/PWA/Offline gegen laufende Instanz
```

Der Installer unterstützt `--update`, `--status`, `--uninstall [--yes]`, `--force`, `--debug`, `--non-interactive`, `--help`; Fehler laufen über einen ERR-Trap mit Exit-Code, Zeile, Befehl, Phase, CTID und Logdatei-Auszug (`/tmp/openreader-install-*.log`).

## Live-Nachweis

**Real auf Proxmox VE 9.1.1 getestet (2026-12-30, ProxSmartHome 10.120.1.11):**

- **Frischer Install über den veröffentlichten One-Liner** (`https://raw.githubusercontent.com/HatchetMan111/OpenReader-Proxmox/main/install/openreader.sh`, Commit `64f49b9`, Aufruf `-- --non-interactive --id 126`): **Exit 0**
  - Storage-Auto-Wahl: `local` (Thin-Pool `local-lvm` lehnte korrekt ab, weil die Reserve nicht erfüllt war), Template `debian-13-standard_13.6-1_amd64`, CT **126** `openreader` @ **10.120.1.114:3003** (Worker `:8081`), `unprivileged: 1`, `onboot: 1`, `features: nesting=1,keyctl=1`
  - `systemctl is-active openreader` = `active`; `GET /` = **200**; `GET /manifest.json` = **200** (OpenReader); Worker `GET /health/live` = **200**; `POST /api/auth/sign-in/email` mit dem Installer-Passwort = **200**
  - Images: `ghcr.io/richardr1126/openreader:v5.8.1` (2,61 GB) + `ghcr.io/remsky/kokoro-fastapi-cpu:v0.2.4` (7,79 GB), zusammen ~10,4 GB
- **Disk-Fund & Fix:** Mit dem ursprünglichen Default 12 GB lief der CT auf **99 %** voll (11 GB belegt, 123 MB frei). Konsequenz: Default auf **20 GB** erhöht, apt-Cache-Bereinigung sowie Warnungen bei `< 16 GB` Disk bzw. `< 2 GB` frei im CT eingebaut; der Live-CT wurde per `pct resize 126 rootfs +4G` auf **16 GB** vergrößert (danach 11 GB belegt, 4,0 GB frei).
- **Reboot-Test** (`pct reboot 126`): CT wieder `running`, Service `active`, `GET /` = 200, Worker = 200, IP unverändert `10.120.1.114`, `onboot: 1`. Hinweis: Auf dem stark ausgelasteten Testhost (Load Average 40–70, ~30 laufende CTs auf 4 Kernen) brauchte der Start nach Reboot mehrere Minuten; der fest eingebaute 90-s-Worker-Readiness-Timeout des Upstreams führte zu 2 Container-Restarts (Docker `restart: unless-stopped`), danach war der Stack gesund. Auf normaler Last startet der Stack in ~1–2 min.
- **Update-Test** (veröffentlichter One-Liner `-- --update --id 126`, zuletzt mit Commit `5c726ed`): **Exit 0**, Version `v5.8.1 → v5.8.1` (aktuellstes Release), **Konfigurations-Hash unverändert** (`763ffec37362…` vor/nach), `.env.bak`/`docker-compose.yml.bak` angelegt, Daten-Marker (`data/live-test-marker.txt`) erhalten, Service/UI/Worker wieder grün.
- **Funktionstest TTS:** Fiktiven Demo-Text (`Die Reise zur Lichtung`, 1,7 KB, TXT) per UI hochgeladen (1 Item, Sprache `de`), Reader `/html/<id>` geöffnet, Wiedergabe gestartet: Kokoro meldet `POST /v1/audio/speech` = **200**, Player zeigt `Playing | 0:12 / ~2:11 | 90% ahead` mit Wort-Highlighting. Auf dem ausgelasteten Host schlug der Default-Segment-Timeout (30 s) zunächst mit `TtsProviderFailedError: … timed out after 30000ms` fehl → `COMPUTE_TTS_PLAYBACK_SEGMENT_TIMEOUT_MS=180000` in die Compose-Datei (Commit `5c726ed`) und per `--update` ausgerollt; danach lief die Wiedergabe (im Test bis 1:13 beobachtet).
- **UI-Check** (`harness/ui_check.py`, Playwright/Chromium per SSH-Tunnel mit Host-Resolver gegen die Live-Instanz): **65 grün, 0 Probleme, 55 Upstream-Hinweise**
  - Login über `/signin` (E-Mail + Passwort) OK; Privacy-Consent-Dialog beim ersten Login bestätigt
  - Mobile **320/360/375/390/414/430 px** + Tablet/Desktop **768/1024/1280/1440/1920 px**: kein horizontaler Overflow, `scrollX=0`, keine Überläufer; `/app`-Inputs ≥ 16 px
  - Settings (`/app/settings`) 1440/390 px und Login (`/signin`) 1440/390/320 px ohne Overflow; Upstream-Hinweise: Login-/Settings-Inputs 12–14 px, Touch-Ziele 16–39 px, kleinere Icon-Buttons (nicht durch Installer änderbar)
  - Browser-Konsole/Netzwerk: keine unerwarteten Fehler/404; mit „Decline Non-Essential“ **0 externe Requests** von 102 (alle an `10.120.1.114:3003`/`:8081`)
- **PWA/Offline:** `/manifest.json` (200, `application/manifest+json`; `name`/`short_name` = OpenReader, `display: standalone`), Icons 192×192 + 512×512 maskierbar (200, korrekte naturalWidth), `apple-touch-icon` 180×180, `viewport-fit=cover`. Upstream fehlen `start_url`, `theme_color`, `background_color`, `theme-color`-Meta und ein Service Worker (`/sw.js` = 404). **Offline: online-only** – Reload ohne Netz schlägt erwartungsgemäß fehl; keine Fake-Daten. Volle Installierbarkeit nur über HTTPS-Reverse-Proxy (LAN-HTTP ist kein Secure Context).
- **Vorschaubilder:** `docs/preview.png` (1440×900) und `docs/preview-mobile.png` (390×844) – echte Live-UI im Reader mit dem fiktiven Demo-Text „Die Reise zur Lichtung“, Wort-Highlighting und Kokoro-Player; keine echten Personendaten.
- **Daten nach Test:** Der fiktive Demo-Text liegt als Beispiel-Dokument in der Live-Instanz; Admin `admin@openreader.local` (Initial-Passwort nur im Installer-Log, nicht im Repo). CT **126** bleibt auf Wunsch als Live-Instanz auf ProxSmartHome (`http://10.120.1.114:3003`).
- **Tests im Repo:** `bash -n`, `shellcheck -S warning` clean; Mock-Harness **293/293 Assertions grün**.
