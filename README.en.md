# GoWave Pro Installer

**Panel, node and subscriptions behind Nginx. One script, two hostnames, four transports.**

[Русский](README.md) · [Installer](gowave-pro.sh) · [GoWave](https://github.com/aaaSaZaN/gowave)

| Transport | Public hostname | Port |
| --- | --- | --- |
| VLESS + REALITY | Panel and node hostname | 443/TCP |
| VLESS + WebSocket + TLS | Subscription hostname | 443/TCP |
| VLESS + XHTTP + TLS | Subscription hostname | 443/TCP |
| Trojan + gRPC + TLS | Subscription hostname | 443/TCP |

## Quick start

1. Prepare a clean **Debian 12** or **Ubuntu 24.04** VPS with Bash, curl, Python 3 and systemd. Make TCP ports **80** and **443** reachable from the internet.
2. Point two hostnames, such as `panel.example.com` and `sub.example.com`, to the VPS. Disable CDN proxying on both. Remove stale AAAA records if IPv6 is not configured.
3. Download [gowave-pro.sh](gowave-pro.sh) to the VPS, review it, then use an interactive SSH terminal:

```bash
bash gowave-pro.sh --check
sudo bash gowave-pro.sh
```

The check does not install anything. On the second command, type `yes` and enter the two hostnames without `https://`. The installer creates an admin automatically and displays the credentials once. Save them in a password manager and use the exact panel URL printed at the end.

## What gets configured

- GoWave with SQLite, a local node, Nginx and the subscription page.
- A profile, four inbounds, public hosts on TCP 443 and the **Gowave Reality** squad. Assign the squad to a user in the panel and use that user's subscription URL.
- A **Let's Encrypt** certificate covering both hostnames. Certbot obtains it via HTTP-01 and renews it via a systemd timer; Nginx reloads its configuration after renewal. Keep TCP 80 reachable.
- The transport backends bind to loopback. Do not expose ports 2222 or 18501–18503 to the internet.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Domain validation fails | DNS, disabled CDN proxying and public access to TCP 80. |
| Nginx does not start | `sudo nginx -t` and `sudo journalctl -u nginx -n 50`. |
| The node does not start | `sudo journalctl -u gowave-node -n 50`. |
| Check certificate renewal | `systemctl list-timers --all 'certbot*'` and `sudo certbot renew --dry-run`. |

Do not delete the panel data if installation fails. The script does not upgrade, migrate or overwrite an existing deployment.

## Status and limitations

This independent wrapper extends the [GoWave](https://github.com/aaaSaZaN/gowave) installer and targets GoWave **v1.5.0**. It downloads two upstream scripts from a pinned revision and verifies their SHA-256 hashes. Syntax and configuration generation are checked separately; a full VPS deployment and real client connections have not been verified. Start with a test server.

Additional VPS nodes and KotFeth routing rules are not included. The latter requires the original export. Remove passwords, tokens and subscription URLs before sharing logs.
