<h1 align="center">Beacle</h1>
<p align="center">
  <img src="https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS-0078d6" alt="Platform: Windows, Linux, macOS">
  <img src="https://img.shields.io/badge/frontend-Flutter-02569B?logo=flutter&logoColor=white" alt="Frontend: Flutter">
  <img src="https://img.shields.io/badge/backend-Go-00ADD8?logo=go&logoColor=white" alt="Backend: Go">
  <img src="https://img.shields.io/badge/protocol-WebSocket-4285F4" alt="Protocol: WebSocket">
  <img src="https://img.shields.io/badge/networking-Tailscale-black?logo=tailscale&logoColor=white" alt="Networking: Tailscale">
  <img src="https://img.shields.io/badge/status-stable-brightgreen" alt="Status: stable">
  <img src="https://img.shields.io/github/license/c-airr/beacle" alt="License">
</p>

<p align="center">
  <a href="https://github.com/c-airr/beacle/actions/workflows/release.yml"><img src="https://github.com/c-airr/beacle/actions/workflows/release.yml/badge.svg" alt="Release workflow"></a>
  <img src="https://img.shields.io/badge/builds-GitHub%20Actions-2088FF?logo=githubactions&logoColor=white" alt="Builds: GitHub Actions">
  <img src="https://img.shields.io/badge/provenance-attested-2ea44f?logo=github&logoColor=white" alt="Provenance: attested">
  <img src="https://img.shields.io/github/v/release/c-airr/beacle" alt="Latest release">
  <img src="https://img.shields.io/github/downloads/c-airr/beacle/total" alt="Total downloads">
</p>

<p align="center">
  <img src="https://img.shields.io/github/stars/c-airr/beacle?style=social" alt="GitHub stars">
  <img src="https://img.shields.io/github/forks/c-airr/beacle?style=social" alt="GitHub forks">
  <img src="https://img.shields.io/github/issues/c-airr/beacle" alt="Open issues">
  <img src="https://img.shields.io/github/issues-pr/c-airr/beacle" alt="Open PRs">
  <img src="https://img.shields.io/github/last-commit/c-airr/beacle" alt="Last commit">
  <img src="https://img.shields.io/github/commit-activity/m/c-airr/beacle" alt="Commit activity">
</p>

<p align="center">
  <img src="https://img.shields.io/github/repo-size/c-airr/beacle" alt="Repo size">
  <img src="https://img.shields.io/github/languages/top/c-airr/beacle" alt="Top language">
</p>

A desktop panel for managing your VPS fleet, so you don't have to juggle SSH sessions across ten terminals anymore. Monitoring, Docker, systemd, reverse proxy, and a map of your infrastructure — all in one app.

**Status: stable** — [2.2.7](https://github.com/c-airr/beacle/releases/tag/2.2.7) is out, with builds for Windows, Linux and macOS.

---

## Screenshots

*Screenshots use example data. Regenerate them with `BEACLE_SCREENSHOTS=<dir> APPDATA=<empty dir> flutter test integration_test/screenshots_test.dart -d windows` (from `app/`).*

### Overview — is everything working?

Fleet totals up top, anything that needs attention right below, then a card per VPS.

![Overview](docs/screenshots/overview.png)

Scroll down for recent agent activity and 24h fleet-wide CPU / RAM / network charts.

![Overview — activity and global charts](docs/screenshots/overview-activity.png)

### Servers — exact host statistics

CPU per core, memory split into apps vs cache, disks, network interfaces, uptime and system info.

![Servers](docs/screenshots/servers.png)

History goes back 7 days. Grey means Beacle was closed and nothing was recorded — red is the server itself having gone away. Drag to scroll back in time, Ctrl+scroll to zoom, click a spike to see what was running.

![Servers — history](docs/screenshots/servers-history.png)

### Docker

Every container across the fleet in one list — logs, exec, stats, restart, stop, remove. Images, volumes, networks and compose are one tab away.

![Docker](docs/screenshots/docker.png)

| Images | Compose |
|---|---|
| ![Docker — images](docs/screenshots/docker-images.png) | ![Docker — compose](docs/screenshots/docker-compose.png) |

### Services

systemd units, processes, screen and nohup sessions side by side, sortable by CPU or memory.

![Services](docs/screenshots/services.png)

Processes you can kill, cron jobs and systemd timers, and the firewall with the ports that are actually listening — each one tab over.

| Processes | Cron | Firewall |
|---|---|---|
| ![Services — processes](docs/screenshots/services-processes.png) | ![Services — cron](docs/screenshots/services-cron.png) | ![Services — firewall](docs/screenshots/services-firewall.png) |

### Proxy

Caddy sites with their upstreams and TLS state, edited from the GUI instead of by hand. A certificate close to expiry is flagged. The port checker tells you whether anything is actually listening.

![Proxy](docs/screenshots/proxy.png)

### Map

Where your servers physically are, grouped by continent.

![Map](docs/screenshots/map.png)

### Alerts

Thresholds breached, with hysteresis so a flapping disk doesn't spam you. Mute, resolve, or jump straight to the VPS.

![Alerts](docs/screenshots/alerts.png)

### SSH

A shell on any server through the agent — no keys or open port 22 — plus saved hosts for machines without one. Snippets keep the commands you type often, and run one on several servers at once.

![SSH](docs/screenshots/ssh.png)

### Files

Browse, edit, upload and rename files on a server, with the folder tree on the left.

![Files](docs/screenshots/files.png)

### Settings

Theme, language, startup and tray behaviour — plus app and agent updates, backend status, notifications, WireGuard and plugins on the other tabs.

![Settings](docs/screenshots/settings.png)

| Updates | Status |
|---|---|
| ![Settings — updates](docs/screenshots/settings-updates.png) | ![Settings — status](docs/screenshots/settings-status.png) |

| Notifications | WireGuard | Plugins |
|---|---|---|
| ![Settings — notifications](docs/screenshots/settings-notifications.png) | ![Settings — WireGuard](docs/screenshots/settings-wireguard.png) | ![Settings — plugins](docs/screenshots/settings-plugins.png) |

---

## What it actually does

Beacle is three components talking to each other over Tailscale:

- **Flutter app (Windows / Linux / macOS)** — the panel you run on your PC
- **Go backend** — runs locally alongside the app (embedded in `beacle.exe`), talks to agents over WebSocket
- **Go agent** — sits on each of your VPS instances (Linux, amd64 or arm64), collects metrics, manages Docker/systemd/proxy

All traffic goes over Tailscale, outbound-only, so you don't need to open any ports or worry about CGNAT. The agent connects to the backend, not the other way around.

### What's in the panel

- **Overview** — the whole fleet at a glance, plus whatever needs attention
- **Servers** — CPU per core, memory, disks, network per VPS, live, with 7 days of recorded history you can scroll back through
- **Docker** — containers, images, volumes, networks, compose; logs and exec included
- **Services** — systemd units, processes, screen and nohup sessions in one sortable list
- **Proxy** — GUI for Caddy or Nginx Proxy Manager, no manual config editing, with a port checker
- **Map** — where your servers physically are
- **Alerts** — thresholds breached (CPU, RAM, disk, server offline), with hysteresis so it doesn't spam every 5 seconds
- **Settings** — theme (dark, light or system), language, startup and tray behaviour, agent updates, backend status
- **Search** — Ctrl+K (⌘K on macOS) or the field in the top bar finds any server, container, service, screen session, proxy site or page and takes you there

---

## Getting it running

You'll need Tailscale installed on your PC and on every VPS you want to connect. Beacle doesn't manage the VPN itself, it just rides on top of it.

1. Grab your platform's build from the [latest GitHub Release](https://github.com/c-airr/beacle/releases/latest) — every binary there is **built by GitHub Actions from this repo**, never uploaded by hand (check the green Actions badge and `gh attestation verify`)

   | Platform | File |
   |---|---|
   | Windows | `beacle-setup-*.exe` (installer) or `beacle-windows-x64.zip` (portable) |
   | Linux | `beacle-linux-x64.tar.gz` |
   | macOS | `beacle-macos.zip` — unsigned, so first launch needs a right-click → Open |

2. On first launch you'll go through a short setup wizard
3. Add your VPS instances from the Tailscale device list
4. On each VPS, run the one-liner the panel gives you

That's it — the agent registers itself and the panel starts getting data. Agents are Linux only, amd64 or arm64, picked automatically by the installer.

### Verify a download (optional)

```bash
# Checksums shipped with every release
sha256sum -c SHA256SUMS.txt

# Prove the file was built by this repository's Release workflow
gh attestation verify ./beacle-setup-2.2.7.exe --repo c-airr/beacle
```

### Cut a release (maintainers)

```bash
# Use the new version you intend to release, e.g. 2.2.8.
git tag 2.2.8
git push origin 2.2.8
# or: Actions → Release → run workflow → tag 2.2.8

# A build to try out first: "test" in the tag makes it a pre-release that no
# one gets automatically. Install it by hand; Settings → Updates lists its
# agent as TEST BUILD for one server.
git tag 2.0.1-test1
git push origin 2.0.1-test1
```

Do **not** upload app or agent binaries by hand. The workflow builds them on `windows-latest`, `ubuntu-latest` and `macos-latest`, attaches SLSA provenance attestations, and publishes the GitHub Release.

---

## Roadmap

### Shipped

- [x] Single WebSocket tunnel agent ↔ backend (register, snapshots, commands, power modes)
- [x] Backend embedded in the app's lifecycle
- [x] Tailscale `serve` + Windows firewall helpers
- [x] Agent deploy and updates straight from GitHub Releases, per architecture
- [x] The full UI — Overview, Servers, Docker, Services, Proxy, Map, Alerts, Settings
- [x] Onboarding and a VPS install one-liner
- [x] Adaptive refresh (active / eco / sleep) without dropping the WebSocket
- [x] Recorded history with pannable charts; agents buffer samples while the panel is away
- [x] Windows installer, Linux tarball, macOS bundle — all built and attested by CI

### Next

- [x] Light theme — 2.1: Dark, Light (soft grey, not white) or follow the OS
- [x] Translations — 2.1: the whole panel in English, Polish, German, Spanish, French, Italian, Portuguese and Simplified Chinese
- [x] Search — 2.1: Ctrl+K (⌘K) finds servers, containers, services, sites and pages
- [ ] Signed and notarised macOS builds (right-click → Open until then)

### v2.0 — platform

- **Plugin system** — ships in 2.2: Lua plugins add metrics, alerts, tabs and
  server cards without forking core, installed from Settings with one click
  ([how to write one](docs/plugins/README.md))
- **Architecture refresh** — cleaner separation for long-term maintenance
- **No Tailscale requirement** — WireGuard transport ships in 2.0
- **SSH terminal and file explorer** — ship in 2.0, through the agent (no SSH
  keys, no open port 22); each opens fullscreen, in a split view or in its
  own window
- UI refresh and improved navigation
- Performance and UX improvements across the board

---

## Stack

Dart (Flutter) · Go · WebSocket · Tailscale

## Contributing

Issues and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Beacle 2.0 and later is licensed under the
[GNU General Public License v3.0](LICENSE). Releases before 2.0 stay under
the MIT License. Copies of 2.0.0–2.0.5 already obtained under the MIT
License, which those releases shipped with, keep the rights it granted.

The alert sounds in `app/assets/sounds/` are synthetic tones generated for
Beacle. The world maps come from Natural Earth (public domain).
