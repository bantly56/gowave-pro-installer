# VPN Panel Installer

[![Offline tests](https://github.com/bantly56/gowave-pro-installer/actions/workflows/offline.yml/badge.svg?branch=main)](https://github.com/bantly56/gowave-pro-installer/actions/workflows/offline.yml)

**Install GoWave or 3x-ui on your VPS. One installer with a panel selector, automatic HTTPS and subscriptions.**

[Русский](README.md) · [Installer](gowave-pro.sh) · [GoWave](https://github.com/aaaSaZaN/gowave) · [3x-ui](https://github.com/MHSanaei/3x-ui) · [Changelog](CHANGELOG.md) · [Function reference](FUNCTIONS.md)

> [!TIP]
> **Check your VPS IP against blocklists**
> Open [Cheburcheck](https://cheburcheck.ru/check), enter your public VPS IP and click **Check**. No GoWave installation is required. [SSH command](#check-an-ip-over-ssh).

| Transport | Public hostname | Port |
| --- | --- | --- |
| VLESS + REALITY | Panel and node hostname | 443/TCP |
| VLESS + WebSocket + TLS | Subscription hostname | 443/TCP |
| VLESS + XHTTP + TLS | Subscription hostname | 443/TCP |
| Trojan + gRPC + TLS | Subscription hostname | 443/TCP |

> GoWave checks frontend readability for its service account, including installations with `umask 077`.
> GoWave verifies local HTTP-01 responses for both names before requesting a certificate; external DNS and reachability are checked separately.

## Quick start

One command opens the menu: **1. GoWave stable**, **2. 3x-ui**, **3. GoWave Preview**, **0. Exit**. Stable keeps the existing Nginx, DNS and subscription setup wizard. Preview is an experimental snapshot for fresh test VPS deployments only.

1. Prepare a clean **Debian 12**, **Ubuntu 24.04**, or **Ubuntu 26.04** VPS with Bash, curl, Python 3 and systemd. For GoWave, make TCP ports **80** and **443** reachable from the internet.
2. A fresh GoWave install offers free automatic hostnames with DNS checks by default; you can also supply your own two hostnames. For your own names, point A/AAAA to the VPS, disable CDN proxying and remove stale AAAA records.
3. In an interactive SSH terminal as `root`, paste **one command**:

```bash
curl -fsSL 'https://raw.githubusercontent.com/bantly56/gowave-pro-installer/main/gowave-pro.sh' -o gowave-pro.sh && bash gowave-pro.sh
```

In GoWave mode, the wizard checks the OS, required tools and local ports before domain setup. If you are not `root`, replace `&& bash` with `&& sudo bash`. To check without installing, run `bash gowave-pro.sh --check` separately. Choose the hostnames, confirm installation, then select the resource and routing profiles. Enter your own hostnames without `https://`. After installation and health checks, the terminal shows the website, exact panel URL, subscription page, and the newly generated admin username and password together. Save the credentials in a password manager: they are not saved to the installer log. If you miss them, use `gowave cli` to list administrators or change the password without reinstalling.

On Ubuntu 26.04, after you confirm installation, the script refreshes APT indexes and checks that Nginx, its stream module, Certbot, nftables, and jq can be installed. Certbot requires the `universe` component. The separate `--check` command neither updates package indexes nor installs packages.

The **3x-ui module 1.1.5** installs [3x-ui v3.12.0](https://github.com/MHSanaei/3x-ui/releases/tag/v3.12.0) on a dedicated clean VPS. Enter a separate **panel hostname** and **VPN hostname**, or let the wizard generate and verify a pair of free names. REALITY SNI uses the verified VPN hostname. Enter `1` to consent to HTTPS and `1` again to start.

After HTTPS succeeds, the installer creates **VLESS REALITY**, **VLESS WebSocket + TLS**, **VLESS XHTTP + TLS**, **Trojan gRPC + TLS**, one starter client, and private **Happ/raw** and **Mihomo** subscriptions. All four links use the VPN hostname on TCP **443**. HTTP-01 also needs inbound TCP **80**. The local backend ports are not exposed.

The subscription routing choices are default, all traffic via VPN, private networks direct, and private networks plus `.ru/.su/.рф` domains direct. Import the **subscription**, not an individual transport URL, to use these rules. Do not select `DIRECT` in the Mihomo `PROXY` group when all traffic should use the VPN. The choices do not modify Xray server-side rules. GoWave's Mihomo templates are not imported directly into 3x-ui.

**Named Happ profiles in 3x-ui.** Select `5` in the routing menu: RoscomVPN DEFAULT/WHITELIST, PinRouting DEFAULT/WHITELIST/BASIC and Happ selective VPN (Kemko). The installer downloads only the selected profile and checks its SHA-256 before installation. It is included in the Happ subscription; the Mihomo subscription keeps its defaults.

If public setup fails or SSH-only mode is selected, the panel remains available over SSH. Keep complete admin and subscription URLs and passwords private. Use `--status-3xui` for 3x-ui diagnostics. Use `--backup-3xui` for 3x-ui database backups; `--replace-panels` still applies only to GoWave.

**REALITY compatibility.** The new profiles use the built-in `chrome` fingerprint and do not lower `Min Client Ver`. See the [3x-ui REALITY guide](https://github.com/MHSanaei/3x-ui/blob/v3.12.0/docs/content/docs/en/config/reality.mdx).

A clean install stops without removing leftover panel binaries or systemd service files. GoWave displays final credentials only after successful local HTTP health checks.

## Check an IP over SSH

Run these commands in order: the first downloads the current script, the second checks your IP. Replace `YOUR_VPS_IP` with your address. No installation or `sudo` is needed.

```bash
curl -fsSL 'https://raw.githubusercontent.com/bantly56/gowave-pro-installer/main/gowave-pro.sh' -o gowave-pro.sh
bash gowave-pro.sh --check-ip YOUR_VPS_IP
```

Supply up to two space-separated IPv4 or IPv6 addresses. The service receives the queried IPs and sees the request source IP. No domain names, keys or panel data are sent. The result does not affect installation or routing. The command exits with 0 if all lookups returned a result, including blocklist hits, and 2 for unavailable results or invalid IP addresses. A clean lookup does not prove that the VPS is reachable from any particular ISP.

The installer also offers the lookup after domain selection. It is off by default.

## Existing installation maintenance

Re-running the saved installer detects a single managed panel and opens the maintenance menu instead of reinstalling. Run `sudo bash gowave-pro.sh --manage` explicitly. The menu exposes local diagnostics, resources, backup and verification, isolated restore preparation, GoWave hardening or 3x-ui TLS and repair preview. It does not update, reinstall, delete or change domains automatically.

`sudo bash gowave-pro.sh --audit-gowave [--json]` checks root-owned code/config and effective systemd protections, the update watcher and the node-management firewall. This is a local hardening check, not a complete vulnerability audit.

`sudo bash gowave-pro.sh --migration-check-3xui DIR [--json]` verifies a 3x-ui backup's digest and SQLite schema, identifies selected known importer limitations and duplicate client identifiers without printing credentials. It does not import data.

Stable GoWave v1.5.0 remains default. Option 3 selects the explicitly experimental, unmodified upstream dev-644e7af [snapshot and corresponding source](https://github.com/bantly56/gowave-pro-installer/releases/tag/gowave-preview-644e7af) on a fresh test VPS. Existing deployments are never switched to dev automatically. Exact binary and frontend SHA-256 digests are pinned and verified before stopping existing services. [Upstream comparison](UPSTREAM_PARITY.md).

## Installation choices

**Domains.** Enter your own names, or let the wizard generate two random subdomains for the public VPS IPv4 address. It tries [sslip.io](https://nip.io/) first and [xip.nz](https://ec.btit.nz/index.php/xip) if the first pair fails DNS validation. Both names must resolve to exactly the entered IP; if neither pair passes, the wizard offers another attempt or your own names. There is no registration or domain purchase. The names contain the public IP. DNS success does not confirm external port access or that Let's Encrypt will issue a certificate. For long-term use, prefer your own domain.

**Panel resources.** The default lightweight profile uses 2 background workers instead of 12, polls the node every 30 seconds instead of 15, and caps the subscription user cache at 512 instead of 10,000. It reduces background work and bounds cache size; bulk jobs may take longer and statistics may lag. The standard profile leaves GoWave defaults unchanged. Subscriptions and all four transports remain enabled. Live CPU/RAM savings have not been measured.

| Routing choice | What Happ receives |
| --- | --- |
| Standard | Leaves the subscription rules unchanged. |
| Full VPN | No GoWave Pro exclusions for traffic handled by Happ. |
| LAN direct | Private IPv4/IPv6 goes direct; everything else through the VPN. |
| RU domains direct | `.ru`, `.su`, `.рф` domains and private addresses go direct; everything else uses the VPN. This is not IP geolocation. |
| Custom profile | Choose a local Happ JSON export or a file containing a `happ://routing/add/…` or `happ://routing/onadd/…` link. |
| Ready-made profiles | Choose **6** in the installer to download a named profile automatically. |

**Happ catalog**

| Profile | Intended behavior |
| --- | --- |
| RoscomVPN DEFAULT | Broad split routing: RU/BY direct, selected services via VPN, and ad filtering. |
| RoscomVPN WHITELIST | Direct routes are limited to the profile's allowlists. |
| PinRouting DEFAULT | Split routing using PinRouting's rules and ad filtering. |
| PinRouting WHITELIST | Direct access for allowlisted services and system exceptions. |
| PinRouting BASIC | Minimal rules for system notifications. |
| Happ selective VPN (Kemko) | Only listed resources use the VPN; the rest go direct. |

List profiles without installing: `bash gowave-pro.sh --list-happ-profiles`. The installer fetches **only the selected JSON**, verifies its pinned SHA-256, and never executes it. The author's geodata URLs and DNS settings remain part of the Happ client profile. Offline tests do not verify client behavior or geodata availability.

Only Happ gets these presets via the `routing` header on the ordinary personal subscription URL. Do not append a forced client-format suffix such as `/xray-json`. Refresh the subscription and reconnect. The Happ selection does not change server-side Xray routing or other clients’ templates. Use a trusted export, because clients receive its DNS and geodata settings. The encoded header is limited to 7,600 bytes; invalid profiles are not applied.

### Preview routing without installing

```bash
bash gowave-pro.sh --list-routing-profiles
bash gowave-pro.sh --check-happ-profile ./happ.json
```

The first command lists the Happ and Mihomo choices in wizard order. The second runs the installer's validator against a local Happ JSON or deeplink file and reports the resulting header size. Neither command downloads profiles or contacts the panel. Validation does not verify external geodata availability or routing on a real device.

### Separate Mihomo choice

The installer has **a second menu**. Keep the GoWave default or pick **CatFeth Quantum Direct**, **Quantum Proxy**, or **Quantum Direct iOS**. Direct sends unmatched traffic directly, Proxy sends it through the VPN, and iOS is a Direct variant for Mihomo-based clients on iOS.

The script fetches the selected YAML and saves a **named template under Subscriptions → Templates**. It then assigns it to the Mihomo response rule. Use the ordinary personal subscription URL without the explicit `/mihomo` suffix, which can bypass response rules. The Happ selection remains independent. The template uses the author's DNS configuration and remote rule sets.

### Profile authors

- **CatFeth** — Quantum Direct, Quantum Proxy, and Quantum Direct iOS.
- **hydraponique** — RoscomVPN DEFAULT and WHITELIST.
- **pincetgore** — PinRouting DEFAULT, WHITELIST, and BASIC.
- **kemko** — Happ selective VPN.

## Clean replacement of an existing panel

On a dedicated VPN server, replacement mode recognizes typical **3x-ui / 3x-ui-pro, GoWave and Remnawave** deployments. Take a VPS snapshot first: old VPN connections will be interrupted.

```bash
curl -fsSL 'https://raw.githubusercontent.com/bantly56/gowave-pro-installer/main/gowave-pro.sh' -o gowave-pro.sh && bash gowave-pro.sh --replace-panels
```

For a read-only preview, run `sudo bash gowave-pro.sh --check-replace` separately. To confirm replacement, type `REPLACE VPN PANELS`. The script keeps previous files under `/root/gowave-replaced.*`, stops recognized services and containers, then starts a new GoWave installation with an empty database and a new admin. Users, VPN credentials and subscriptions are not migrated. Docker volumes and existing TLS certificates are not deleted; old containers are kept stopped. Replacement stops if the web server configuration is not recognized or Caddy/Apache is present. Starting with 1.0.1, the exact managed 3x-ui HTTPS gateway and its dedicated renewal timer are recognized; altered configurations are rejected. Preflight 1.0.3 checks the host before and after archiving existing GoWave. Both managed GoWave → GoWave and 3x-ui → GoWave completed live replacement on a dedicated Ubuntu 26.04.1 amd64 VPS with archives preserved and four working transports. Replacement is a fresh installation, not user migration.

Before stopping the old panel, the script checks DNS: it asks for both of your own hostnames and the public VPS IP, or just a public IPv4 when generating automatic names. If the VPS has both A and AAAA records, enter both IP addresses separated by a space. Both hostnames must resolve exclusively to the listed addresses. Run the same read-only DNS check separately with:

```bash
bash gowave-pro.sh --check-dns panel.example.com sub.example.com YOUR_VPS_IP
```

This checks responses from the VPS resolver, not external access to TCP 80/443. A host-wide lock rejects simultaneous runs of this installer. If stopping the old stack or freeing ports fails **before the upstream GoWave installer starts**, the script attempts to restore files and the previous service and container states. The backup directory's `phase` file records the checkpoint and outcome. Once the upstream installer starts, full automatic rollback is not attempted; use a VPS snapshot.

## What gets configured

- Original GoWave Pro landing page on the main domain, served by Nginx. It needs no external template, JavaScript or assets.
- GoWave with SQLite, a local node, Nginx and the subscription page.
- A profile, four inbounds, public hosts on TCP 443 and the **Gowave Reality** squad. Assign the squad to a user in the panel and use that user's subscription URL.
- A **Let's Encrypt** certificate covering both hostnames. Certbot obtains it via HTTP-01 and renews it via a systemd timer; Nginx reloads its configuration after renewal. Keep TCP 80 reachable.
- The transport backends bind to loopback. Do not expose ports 2222 or 18501–18503 to the internet.

## Local Xray config editor

New GoWave installations include **Xray Config Studio**; existing servers can add it with `sudo bash gowave-pro.sh --install-xray-editor`. 3x-ui also has its own built-in editor.

From your computer, open the SSH tunnel:

```bash
ssh -t -o ExitOnForwardFailure=yes -L 127.0.0.1:17892:127.0.0.1:17892 root@VPS_IP gowave-xray-editor
```

Open `http://127.0.0.1:17892/`. The page imports, assembles, and exports draft JSON without uploading it or applying changes. Browser checks are structural; run the Xray core's configuration test before applying. Press Ctrl+C to stop the editor. The `--html` mode also works offline.

## VPS resources (both panels)

`bash gowave-pro.sh --resources` (or `--resources --json`) shows logical CPUs, 1/5/15-minute load averages, available RAM/swap, free space and inodes without root, a running panel or network access. Load average is not CPU utilization; thresholds only warn. It changes no services/files and does not benchmark VPN traffic.

GoWave `--status` checks the certificates actually served on local Nginx for both hostnames, including trust, identity and more than 14 days of validity.

## Diagnostics and backups

```bash
sudo bash gowave-pro.sh --status
sudo bash gowave-pro.sh --status --json
sudo bash gowave-pro.sh --backup
sudo bash gowave-pro.sh --verify-backup /var/backups/gowave-pro/ARCHIVE_NAME.tar.gz
sudo bash gowave-pro.sh --prepare-restore /var/backups/gowave-pro/ARCHIVE_NAME.tar.gz
```

- **Diagnostics** requires HTTP 200 from the local panel health API and HTTP 204 from subscription CORS (no redirects), checks services, Nginx configuration, TCP listeners, local HTTPS for the panel and subscriptions, the Certbot timer and 14 days of certificate validity. Exit status 1 means a check failed. The report does not print domain names, IPs, credentials or subscription URLs. It does not test client traffic over the internet.
- **Backup** takes a consistent SQLite snapshot without stopping the panel and includes available deployment configuration. The archive and its sibling `.sha256` are under `/var/backups/gowave-pro` and are root-only. The backup **may contain secrets**; keep it private and do not attach it to bug reports.
- **Verification** checks the digest, archive contents and SQLite database. It neither installs nor restores anything. Use `--prepare-restore` to unpack verified copies into a private `restore-*` directory without overwriting live files. This is not a full VPS image: TLS private keys, Docker volumes and remote nodes are excluded.

Developer smoke tests: `python3 test-operator.py` and `python3 test-install-profiles.py`, `python3 test-cheburcheck.py`. They run offline without installing GoWave or touching a VPS.

GitHub Actions checks installer syntax, routing, diagnostics, backups and IP lookup on pushes and pull requests to `main`. These tests do not install GoWave or contact a VPS or Cheburcheck.

3x-ui diagnostics: `sudo bash gowave-pro.sh --status-3xui` (add `--json` for JSON). Checks local services, sockets and Nginx configuration without restarting services. After the first successful download the module is cached in the root-only `/var/cache/gowave-pro/` directory. Diagnostics, repair preview and backup operations can run without GitHub using the exact pinned version. Every invocation verifies SHA-256 again; corrupted or obsolete copies are never executed. If the cache is unavailable or unsafe, the module is downloaded again. Does not check DNS, external connectivity, certificate expiry or VPN traffic. Does not print credentials, subscription URLs or the panel address.

3x-ui TLS diagnostics: `sudo bash gowave-pro.sh --tls-3xui` (add `--json` for JSON). Verifies the TLS certificates actually served on local TCP 443 and, in gateway mode, on the internal Nginx port 18444 for both domains. Checks trust, hostname and more than 14 days of validity, plus HTTP/2 negotiation for the VPN backend. This is not a REALITY, VPN traffic, DNS, or external access test. Missing or unrecognized managed HTTPS returns failure (SSH-only mode may be intentional). Does not read the database or private keys, print hostnames or credentials, access GitHub, or change services.

3x-ui repair preview: `sudo bash gowave-pro.sh --repair-plan-3xui` (add `--json` for JSON). Lists checks and next steps for the panel, Nginx, and the managed certificate without applying changes or restarting services. Without managed HTTPS files, SSH mode and incomplete setup cannot be distinguished automatically.

3x-ui SQLite backup: `sudo bash gowave-pro.sh --backup-3xui`. The online snapshot includes panel settings, admins and clients and is stored privately in `/var/backups/gowave-3xui/`. Use the printed directory with `sudo bash gowave-pro.sh --verify-backup-3xui DIR` to check SHA-256 and SQLite integrity. This does not restore data or include Nginx, certificates, or other server files. The database is unencrypted and contains secrets; keep it private.

3x-ui restore staging: `sudo bash gowave-pro.sh --prepare-restore-3xui DIR`. Validates the backup and checks local panel and subscription bindings, then places an independent copy in a private `restore-*` directory. It does not replace the live database, change services, or restore Nginx or TLS material.

### Additional maintenance tools

- `sudo bash gowave-pro.sh --backup-list [--json]` lists local panel database and configuration snapshots, sizes and presence of verification metadata (not an integrity verdict).
- `sudo bash gowave-pro.sh --snapshot-config` stores managed panel, Nginx, systemd and, when HTTPS is configured, TLS certificate/key files in root-only `/var/backups/gowave-config/`. Databases require their own backup command; ACME accounts, Docker images and unrelated services are excluded.
- `sudo bash gowave-pro.sh --verify-config-snapshot DIR` validates SHA-256 and matching TLS key pairs without restoring or modifying services. Snapshots contain unencrypted secrets: keep private.
- `bash gowave-pro.sh --network-report [--json]` reports current TCP algorithm, loaded BBR availability, qdisc and forwarding without modifying kernel settings.
- `sudo bash gowave-pro.sh --restart-panel` requires typing `RESTART PANEL`, only restarts the recognized panel service and checks its active state. Connections may be briefly interrupted; run full diagnostics afterward.

These operations are exposed in the maintenance menu and introduce no dependency on another installer.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Domain validation fails | DNS, disabled CDN proxying and public access to TCP 80. |
| Nginx does not start | `sudo nginx -t` and `sudo journalctl -u nginx -n 50`. |
| The node does not start | `sudo journalctl -u gowave-node -n 50`. |
| Check certificate renewal | `systemctl list-timers --all 'certbot*'` and `sudo bash gowave-pro.sh --test-renewal` (GoWave lineage only). |

Do not delete the panel data if installation fails. Replacement does not migrate data. If it fails after stopping the old panel, keep the backup directory and restore the VPS snapshot for a full rollback. Replacement was live-tested for managed GoWave and 3x-ui on a dedicated VPS; other legacy installation layouts still require separate testing.

## Security notes

- Fresh installations check the pinned Docker and node bootstrap scripts against checksums before running them. The GoWave node release is pinned to `v1.1.7`; review dependency updates separately.
- GoWave-managed Nginx hosts do not write HTTP access logs. Older records, error logs and logs at the hosting provider or other proxies are not changed. Treat personal subscription links as credentials; rotate any links you shared or exposed.
- Newly generated VPN profiles block access to private, loopback and link-local networks from the VPN. This does not change client routing profiles or edit policy on existing servers.
- `bash gowave-pro.sh --status --json` is read-only. It checks the loopback bindings and the node's management-port firewall without printing addresses or secrets. It does not test availability from the internet.
- Backups are **not encrypted**. Keep the archive and checksum private. The checksum detects corruption, not provenance; only restore a copy from a trusted source.

## Status and limitations

This independent wrapper extends the [GoWave](https://github.com/aaaSaZaN/gowave) installer and targets stable GoWave **v1.5.0** and offers a separate experimental **dev-644e7af** snapshot. It downloads two upstream scripts from a pinned revision and verifies their SHA-256 hashes. Stable GoWave and 3x-ui passed live clean-install testing; the experimental Preview has not passed full live-install testing. Managed GoWave and 3x-ui replacement into GoWave passed on a dedicated VPS.

Additional VPS nodes are not deployed. Remove passwords, tokens and subscription URLs before sharing logs.

**Ubuntu compatibility:** preflight 1.0.3 uses `/root/gowave-pro-install.log` (root-only) without changing system `/var/log` permissions. Existing logs are untouched.

**Small VPS:** preflight 1.0.3 stages GoWave release downloads under private disk-backed `/root` directories, cleaned on exit. The system `/tmp` needs 64 MiB free, while the staging disk needs 512 MiB. No changes to tmpfs settings.

**Live VPS QA 2026-12-23:** two clean installs on Ubuntu 26.04.1 LTS amd64 (1 CPU, 956 MiB RAM): 3x-ui v3.12.0 (module 1.1.5) and GoWave v1.5.0 (commit `15cdcf6`, restrictive `umask 077`). For both panels, external HTTPS login, Happ and Mihomo subscriptions, and traffic through all four transports passed (HTTP 200, 4/4). Local diagnostics, TLS, backup integrity, separate restore staging and config snapshots passed. In 1.0.1, both managed GoWave → GoWave and 3x-ui → GoWave replacements also passed with archive preservation, login, subscriptions and 4/4 transports. ARM64, other OS versions, owned registered domains, IPv6 and other legacy layouts were not live-tested. GoWave apt package installation waits up to 300 seconds for the dpkg frontend lock without stopping updates or deleting lock files.
