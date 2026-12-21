#!/usr/bin/env bash
# GoWave Pro: an interactive wrapper for a fresh, dedicated Linux VPS.
set +x
set -Eeuo pipefail

die() { printf 'Ошибка: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'HELP'
GoWave Pro: панель, локальная нода и подписки за Nginx
  sudo bash gowave-pro.sh         Установка на чистый VPS
  bash gowave-pro.sh --check     Проверка VPS без установки
  bash gowave-pro.sh --help      Справка

Для Debian 12 и Ubuntu 24.04. Нужны два DNS-имени этого VPS
(панель + нода на одном домене, подписки на другом) и TCP 80/443.
На обоих доменах отключите CDN-прокси. TLS выпускается и продлевается через Certbot.
HELP
}

case "${1:-}" in
  -h|--help) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; usage; exit 0 ;;
  --check) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; mode=check ;;
  '') [[ $# -eq 0 ]] || die 'Лишние аргументы.'; mode=install ;;
  *) die 'Неизвестный аргумент. См. --help.' ;;
esac

[[ "$(uname -s)" == Linux ]] || die 'Запустите на Linux VPS, не на Windows.'
if [[ $mode == install ]]; then
  (( EUID == 0 )) || die 'Запустите: sudo bash gowave-pro.sh'
  [[ -t 0 && -t 1 ]] || die 'Запустите в интерактивном SSH-терминале, без перенаправления вывода.'
fi

[[ -r /etc/os-release ]] || die 'Не удалось определить дистрибутив.'
. /etc/os-release
case "${ID:-}:${VERSION_ID:-}" in
  debian:12|ubuntu:24.04) ;;
  *) die 'Этот сценарий рассчитан на Debian 12 и Ubuntu 24.04.' ;;
esac
for cmd in curl ss systemctl mktemp sha256sum python3; do
  command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
done
for path in /opt/gowave /opt/gowave-docker /opt/gowave-node \
            /opt/gowave-subpage /opt/gowave-extended \
            /opt/remnawave /opt/remnanode /opt/pasarguard /etc/x-ui \
            /etc/nginx /etc/caddy /etc/apache2 /etc/letsencrypt; do
  if [[ -e "$path" || -L "$path" ]]; then
    die "Найден $path. Этот установщик не заменяет существующую панель или веб-сервер."
  fi
done
state=$(systemctl is-system-running 2>/dev/null || true)
case "$state" in
  running|degraded) ;;
  *) die 'systemd не готов. Запустите на отдельном Linux VPS с systemd.' ;;
esac
busy=$(ss -Hltn 'sport = :80 or sport = :443 or sport = :18501 or sport = :18502 or sport = :18503') ||
  die 'Не удалось проверить TCP-порты.'
if [[ -n $busy ]]; then
  printf '%s\n' "$busy" >&2
  die 'Один из нужных портов уже занят (80, 443, 18501–18503).'
fi
printf 'Проверка пройдена: %s; TCP 80/443 свободны.\n' "${PRETTY_NAME:-$ID}"
if [[ $mode == check ]]; then
  printf 'DNS и доступность портов из интернета этой проверкой не проверяются.\n'
  exit 0
fi

cat <<'PROMPT'
Подготовьте два DNS-имени, указывающих на этот VPS:
  1. Панель + локальная нода, например panel.example.com (без CDN).
  2. Подписки и TLS-транспорты, например sub.example.com (без CDN).
Домены нужно ввести в подсказках установщика GoWave.
Он создаст администратора и покажет пароль один раз. Сохраните его.
PROMPT
read -r -p 'Начать установку на этом чистом VPS? Введите yes: ' answer ||
  die 'Не удалось получить подтверждение.'
[[ $answer == yes ]] || { printf 'Установка отменена.\n'; exit 0; }

tmp=$(mktemp -d -- /tmp/gowave-pro.XXXXXXXX)
trap 'rm -rf -- "$tmp"' EXIT
base='https://raw.githubusercontent.com/aaaSaZaN/gowave/644e7af88d21449ea6d6be061c3bfb1fd005a571'
for name in install.sh install-extended.sh; do
  curl -q --proto '=https' --proto-redir '=https' -fLsS \
    --connect-timeout 15 --max-time 120 --retry 2 \
    -o "$tmp/$name" "$base/$name" || die "Не удалось скачать $name."
  bash -n "$tmp/$name" || die "Ошибка синтаксиса в $name."
done

(
  cd -- "$tmp"
  sha256sum -c --status <<'CHECKSUMS'
ada7512e1b90fbee16085db1c081f9e7d8aff0993f89fa427c90a0faee274355  install.sh
fb6a7c3157f51663c3a12ac2f156d42831bd7389db8292a47cefb8363ede88d0  install-extended.sh
CHECKSUMS
) || die 'Контрольные суммы GoWave не совпали.'
python3 - "$tmp/install-extended.sh" <<'GW_PY'
from pathlib import Path
import json
import sys

file = Path(sys.argv[1])
src = file.read_text(encoding="utf-8")

def replace(old, new):
    global src
    if src.count(old) != 1:
        raise SystemExit(f"Unexpected GoWave installer layout: {old[:85]!r}; refusing to run")
    src = src.replace(old, new)

transports = [
    dict(tag="GOWAVE_VLESS_WS", port=18501, protocol="vless",
         network="ws", settings={"wsSettings":{"path":"/gw-ws"}}),
    dict(tag="GOWAVE_VLESS_XHTTP", port=18502, protocol="vless",
         network="xhttp", settings={"xhttpSettings":{"path":"/gw-xhttp","mode":"stream-up"}}),
    dict(tag="GOWAVE_TROJAN_GRPC", port=18503, protocol="trojan",
         network="grpc", settings={"grpcSettings":{"serviceName":"gw-grpc"}}),
]
inbounds = [
    dict(tag=row["tag"], listen="127.0.0.1", port=row["port"],
         protocol=row["protocol"],
         settings=dict(clients=[], **({"decryption":"none"} if row["protocol"] == "vless" else {})),
         streamSettings=dict(network=row["network"], security="none", **row["settings"]))
    for row in transports
]
replace('    for port in "$APP_PORT" "$SUB_PORT" "$NODE_PORT" "$XRAY_PORT" "$STEAL_TLS_PORT"; do',
        '    for port in "$APP_PORT" "$SUB_PORT" "$NODE_PORT" "$XRAY_PORT" "$STEAL_TLS_PORT" 18501 18502 18503; do')
replace('    for port in "$XRAY_PORT" "$STEAL_TLS_PORT"; do',
        '    for port in "$XRAY_PORT" "$STEAL_TLS_PORT" 18501 18502 18503; do')
replace('    if [ -n "$upstream" ]; then\n',
        r'''    if [[ $site_domain == "$SUB_DOMAIN" ]]; then
        cat <<'GW_TRANSPORTS'
    location = /gw-ws {
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection $gowave_connection_upgrade;
        proxy_read_timeout 1h;
        proxy_pass http://127.0.0.1:18501;
    }
    location ~ ^/gw-xhttp(?:/|$) {
        client_max_body_size 50m;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header Connection "";
        proxy_request_buffering off;
        proxy_buffering off;
        proxy_read_timeout 1h;
        proxy_send_timeout 1h;
        proxy_pass http://127.0.0.1:18502;
    }
    location ^~ /gw-grpc/ {
        client_max_body_size 0;
        grpc_read_timeout 1h;
        grpc_send_timeout 1h;
        grpc_pass grpc://127.0.0.1:18503;
    }
GW_TRANSPORTS
    fi
    if [ -n "$upstream" ]; then
''')
replace('        extended_api POST /config-profiles "$request"',
        "        request=$(jq -ce --argjson extra '" + json.dumps(inbounds, separators=(",",":")) +
        "' '.config.inbounds += $extra' <<<\"$request\")\n" +
        '        extended_api POST /config-profiles "$request"')
replace('extended_configure_node() {', r'''gw_transport_ids() {
    local profile
    extended_api GET /config-profiles
    profile=$(jq -ce --arg uuid "$EXT_PROFILE_UUID" '.response.configProfiles[] | select(.uuid == $uuid)' <<<"$EXT_API_BODY")
    GW_INBOUNDS=$(jq -cer --argjson expected '["GOWAVE_VLESS_REALITY","GOWAVE_VLESS_WS","GOWAVE_VLESS_XHTTP","GOWAVE_TROJAN_GRPC"]' '
        [.inbounds[] | select(.tag as $t | $expected | index($t)) | .uuid] |
        select(length == 4 and all(.[]; type == "string"))' <<<"$profile") ||
        die 'GoWave не вернул четыре ожидаемых inbound.'
    GW_PROFILE_INBOUNDS=$(jq -c '.inbounds' <<<"$profile")
}

gw_transport_hosts() {
    local row tag name alpn inbound request host
    for row in 'GOWAVE_VLESS_WS:GoWave WebSocket:http/1.1' 'GOWAVE_VLESS_XHTTP:GoWave XHTTP:h2,http/1.1' 'GOWAVE_TROJAN_GRPC:GoWave gRPC:h2'; do
        IFS=: read -r tag name alpn <<<"$row"
        inbound=$(jq -er --arg tag "$tag" '.[] | select(.tag == $tag) | .uuid' <<<"$GW_PROFILE_INBOUNDS")
        extended_api GET /hosts
        host=$(jq -ce --arg name "$name" '.response | map(select(.remark == $name)) | first // {}' <<<"$EXT_API_BODY")
        if [[ $host != '{}' ]]; then
            jq -e --arg d "$SUB_DOMAIN" --arg in "$inbound" '
                .address == $d and .port == 443 and .isDisabled == false and
                .securityLayer == "TLS" and .inbound.configProfileInboundUuid == $in' >/dev/null <<<"$host" ||
                die "Имя хоста $name уже занято другой конфигурацией."
            continue
        fi
        request=$(jq -nc --arg name "$name" --arg d "$SUB_DOMAIN" --arg a "$alpn" \
            --arg p "$EXT_PROFILE_UUID" --arg i "$inbound" '
            {remark:$name,address:$d,port:443,sni:$d,host:$d,alpn:$a,securityLayer:"TLS",
             inbound:{configProfileUuid:$p,configProfileInboundUuid:$i}}')
        extended_api POST /hosts "$request"
    done
}

extended_configure_node() {''')
replace('--arg profile "$EXT_PROFILE_UUID" --arg inbound "$EXT_INBOUND_UUID" \'\n            {name: $name, address:',
        '--arg profile "$EXT_PROFILE_UUID" --argjson inbounds "$GW_INBOUNDS" \'\n            {name: $name, address:')
replace('activeInbounds: [$inbound]', 'activeInbounds: $inbounds')
replace('&& port_busy "$XRAY_PORT"; then\n            return 0',
        '&& port_busy "$XRAY_PORT" && port_busy 18501 && port_busy 18502 && port_busy 18503; then\n            return 0')
replace('POST /internal-squads "$(jq -nc --arg name "$name" --arg inbound "$EXT_INBOUND_UUID"',
        'POST /internal-squads "$(jq -nc --arg name "$name" --argjson inbounds "$GW_INBOUNDS"')
replace('{name: $name, inbounds: [$inbound]}', '{name: $name, inbounds: $inbounds}')
replace('    extended_configure_profile\n    extended_configure_host_and_squad\n    extended_configure_node',
        '    extended_configure_profile\n    gw_transport_ids\n    extended_configure_host_and_squad\n    gw_transport_hosts\n    extended_configure_node')
file.write_text(src, encoding="utf-8")
GW_PY
bash -n "$tmp/install-extended.sh"

unset GOWAVE_ACTION GOWAVE_CHANNEL GOWAVE_VERSION
bash "$tmp/install.sh" --stable --version v1.5.0 --lang ru --my-next-install-would-be-manual ||
  die 'GoWave завершил установку с ошибкой. Не удаляйте данные: проверьте сообщение установщика и его лог.'

nginx -t || die 'Проверка конфигурации Nginx не прошла.'
for unit in nginx gowave-node; do
  systemctl is-active --quiet "$unit" || die "Служба $unit не запущена."
done

renew_ok=false
for unit in certbot.timer certbot-renew.timer; do
  if systemctl is-active --quiet "$unit" || systemctl enable --now "$unit" >/dev/null 2>&1; then
    if systemctl is-active --quiet "$unit"; then
      renew_ok=true
      printf 'Автопродление TLS: %s активен.\n' "$unit"
      break
    fi
  fi
done
[[ $renew_ok == true ]] || die 'HTTPS настроен, но таймер Certbot не активен. Проверьте systemctl status certbot.timer.'

# Read only DNS names, never source or display the GoWave environment file.
config=/opt/gowave/.env
[[ -r $config ]] || die 'Не удалось прочитать домены установленного GoWave.'
for key in PANEL_DOMAIN SUB_PUBLIC_DOMAIN; do
  host=$(awk -v key="$key" 'index($0, key "=") == 1 {print substr($0,length(key)+2); exit}' "$config")
  [[ $host =~ ^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z0-9-]+$ ]] ||
    die "Не удалось проверить домен $key."
  curl -q --noproxy '*' -sS --max-time 12 --resolve "$host:443:127.0.0.1" \
    "https://$host/" -o /dev/null ||
    die "Не прошла локальная проверка HTTPS для $host."
  printf 'HTTPS проверен: %s\n' "$host"
done
printf 'Nginx и локальная нода запущены. Адрес панели указан выше.\n'
