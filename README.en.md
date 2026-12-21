# GoWave Pro Installer

**Panel, node and subscriptions behind Nginx. One script, two hostnames, four transports.**

[Русский](README.md) · [Installer](gowave-pro.sh) · [GoWave](https://github.com/aaaSaZaN/gowave) · [Changelog](CHANGELOG.md) · [Function reference](FUNCTIONS.md)

| Transport | Public hostname | Port |
| --- | --- | --- |
| VLESS + REALITY | Panel and node hostname | 443/TCP |
| VLESS + WebSocket + TLS | Subscription hostname | 443/TCP |
| VLESS + XHTTP + TLS | Subscription hostname | 443/TCP |
| Trojan + gRPC + TLS | Subscription hostname | 443/TCP |

## Quick start

1. Prepare a clean **Debian 12** or **Ubuntu 24.04** VPS with Bash, curl, Python 3 and systemd. Make TCP ports **80** and **443** reachable from the internet.
2. Point two hostnames, such as `panel.example.com` and `sub.example.com`, to the VPS. Disable CDN proxying on both. Remove stale AAAA records if IPv6 is not configured.
3. In an interactive SSH terminal, run the two commands **one at a time**. The first downloads the [installer from GitHub](gowave-pro.sh); the second runs it:

```bash
curl -fsSL 'https://raw.githubusercontent.com/bantly56/gowave-pro-installer/main/gowave-pro.sh' -o gowave-pro.sh
sudo bash gowave-pro.sh
```

Run the second command only after the download succeeds. To check the VPS without installing anything, use `bash gowave-pro.sh --check`. When the installer prompts you, type `yes` and enter the two hostnames without `https://`. The installer creates an admin automatically and displays the credentials once. Save them in a password manager and use the exact panel URL printed at the end.

If you connect as `root` and `sudo` is not installed, omit `sudo` from the second command.

## Clean replacement of an existing panel

On a dedicated VPN server, replacement mode recognizes typical **3x-ui / 3x-ui-pro, GoWave and Remnawave** deployments. Take a VPS snapshot first: old VPN connections will be interrupted.

```bash
curl -fsSL 'https://raw.githubusercontent.com/bantly56/gowave-pro-installer/main/gowave-pro.sh' -o gowave-pro.sh
sudo bash gowave-pro.sh --replace-panels
```

For a read-only preview, run `sudo bash gowave-pro.sh --check-replace` separately. To confirm replacement, type `REPLACE VPN PANELS`. The script keeps previous files under `/root/gowave-replaced.*`, stops recognized services and containers, then starts a new GoWave installation with an empty database and a new admin. Users, VPN credentials and subscriptions are not migrated. Docker volumes and existing TLS certificates are not deleted; old containers are kept stopped. Replacement stops if the web server configuration is not recognized or Caddy/Apache is present.

Before stopping the old panel, the script asks for both hostnames and the public VPS IP. If the VPS has both A and AAAA records, enter both IP addresses separated by a space. Both hostnames must resolve exclusively to the listed addresses. Run the same read-only DNS check separately with:

```bash
bash gowave-pro.sh --check-dns panel.example.com sub.example.com YOUR_VPS_IP
```

This checks responses from the VPS resolver, not external access to TCP 80/443. A host-wide lock rejects simultaneous runs of this installer. If stopping the old stack or freeing ports fails **before the upstream GoWave installer starts**, the script attempts to restore files and the previous service and container states. The backup directory's `phase` file records the checkpoint and outcome. Once the upstream installer starts, full automatic rollback is not attempted; use a VPS snapshot.

## What gets configured

- GoWave with SQLite, a local node, Nginx and the subscription page.
- A profile, four inbounds, public hosts on TCP 443 and the **Gowave Reality** squad. Assign the squad to a user in the panel and use that user's subscription URL.
- A **Let's Encrypt** certificate covering both hostnames. Certbot obtains it via HTTP-01 and renews it via a systemd timer; Nginx reloads its configuration after renewal. Keep TCP 80 reachable.
- The transport backends bind to loopback. Do not expose ports 2222 or 18501–18503 to the internet.

## Diagnostics and backups

```bash
sudo bash gowave-pro.sh --status
sudo bash gowave-pro.sh --status --json
sudo bash gowave-pro.sh --backup
sudo bash gowave-pro.sh --verify-backup /var/backups/gowave-pro/ARCHIVE_NAME.tar.gz
sudo bash gowave-pro.sh --prepare-restore /var/backups/gowave-pro/ARCHIVE_NAME.tar.gz
```

- **Diagnostics** checks services, Nginx configuration, TCP listeners, local HTTPS for the panel and subscriptions, the Certbot timer and 14 days of certificate validity. Exit status 1 means a check failed. The report does not print domain names, IPs, credentials or subscription URLs. It does not test client traffic over the internet.
- **Backup** takes a consistent SQLite snapshot without stopping the panel and includes available deployment configuration. The archive and its sibling `.sha256` are under `/var/backups/gowave-pro` and are root-only. The backup **may contain secrets**; keep it private and do not attach it to bug reports.
- **Verification** checks the digest, archive contents and SQLite database. It neither installs nor restores anything. Use `--prepare-restore` to unpack verified copies into a private `restore-*` directory without overwriting live files. This is not a full VPS image: TLS private keys, Docker volumes and remote nodes are excluded.

Developer smoke tests: `python3 test-operator.py`. They run offline without installing GoWave or touching a VPS.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Domain validation fails | DNS, disabled CDN proxying and public access to TCP 80. |
| Nginx does not start | `sudo nginx -t` and `sudo journalctl -u nginx -n 50`. |
| The node does not start | `sudo journalctl -u gowave-node -n 50`. |
| Check certificate renewal | `systemctl list-timers --all 'certbot*'` and `sudo bash gowave-pro.sh --test-renewal` (GoWave lineage only). |

Do not delete the panel data if installation fails. Replacement does not migrate data. If it fails after stopping the old panel, keep the backup directory and restore the VPS snapshot for a full rollback. Replacement has not been tested on a live VPS.

## Status and limitations

This independent wrapper extends the [GoWave](https://github.com/aaaSaZaN/gowave) installer and targets GoWave **v1.5.0**. It downloads two upstream scripts from a pinned revision and verifies their SHA-256 hashes. Syntax and configuration generation are checked separately; a full VPS deployment and real client connections have not been verified. Start with a test server.

Additional VPS nodes and KotFeth routing rules are not included. The latter requires the original export. Remove passwords, tokens and subscription URLs before sharing logs.

## Design reference

[gowave-auto-nginx](https://github.com/satanmaker/gowave-auto-nginx/tree/fe5964a52ec4d2fd003fd02858fb2acdfd006938) inspired the early DNS checks, mutation lock, recovery checkpoints and scoped certificate-renewal test. These are independently implemented without importing its modules. This installer does not add remote SSH, replace the system resolver or firewall using the reference project, or submit VPS addresses to external diagnostic services.
