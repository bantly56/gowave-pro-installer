#!/usr/bin/env bash
# GoWave Pro: an interactive wrapper for a dedicated Linux VPS.
set +x
set -Eeuo pipefail

die() { printf 'Ошибка: %s\n' "$*" >&2; exit 1; }

check_chebur_ip() {
  if ! command -v python3 >/dev/null || ! command -v curl >/dev/null; then
    printf '%s\n' 'Cheburcheck: нужны python3 и curl.' >&2
    return 2
  fi
  python3 - "$@" <<'GOWAVE_CHEBURCHECK'
import ipaddress
import json
import subprocess
import sys

try:
    addresses = []
    for value in sys.argv[1:]:
        ip = ipaddress.ip_address(value)
        if "%" in value or not ip.is_global or ip.is_multicast or ip.is_reserved or getattr(ip, "ipv4_mapped", None):
            raise ValueError
        if ip not in addresses:
            addresses.append(ip)
    if not 1 <= len(addresses) <= 2:
        raise ValueError
except ValueError:
    print("Cheburcheck: укажите один или два публичных IPv4/IPv6.", file=sys.stderr)
    sys.exit(2)

failed = False
for ip in addresses:
    try:
        # Keep the destination fixed and do not follow redirects or load ~/.curlrc.
        response = subprocess.run(
            ["curl", "-q", "--fail", "--silent", "--proto", "=https",
             "--connect-timeout", "3", "--max-time", "7", "--max-filesize", "131072",
             "--header", "Accept: application/json", "--get",
             "--data-urlencode", f"target={ip}", "https://cheburcheck.ru/api/v1/check"],
            capture_output=True, check=True, timeout=8,
        )
        result = json.loads(response.stdout)
        if not isinstance(result, dict) or ipaddress.ip_address(result.get("target")) != ip:
            raise ValueError
        blocked = result.get("blocked")
        subnets = result.get("blocked_subnets")
        if type(blocked) is not bool or (subnets is not None and not isinstance(subnets, list)):
            raise ValueError
    except (OSError, ValueError, subprocess.SubprocessError):
        print(f"Cheburcheck: {ip} — результат недоступен.", file=sys.stderr)
        failed = True
        continue
    verdict = "найден в списках блокировок" if blocked or subnets else "совпадений в списках не найдено"
    print(f"Cheburcheck: {ip} — {verdict}.")
print("Это сверка со списками, а не проверка доступности VPS из сети оператора.")
sys.exit(2 if failed else 0)
GOWAVE_CHEBURCHECK
}

offer_chebur_ip_check() {
  local answer
  local -a ips=()
  printf '%s\n' 'Cheburcheck: сверка с публичными списками. При согласии сервис получит только выбранные IP как параметры запроса.'
  read -r -p 'Проверить IP VPS через cheburcheck.ru? [y/N]: ' answer || return 0
  case "${answer,,}" in
    y|yes|д|да) ;;
    *) return 0 ;;
  esac
  if [[ -v 'gw_ips[0]' ]]; then
    ips=("${gw_ips[@]}")
  else
    read -r -p 'Публичный IPv4/IPv6 этого VPS (до двух IP через пробел): ' -a ips || return 0
  fi
  if (("${#ips[@]}" < 1 || "${#ips[@]}" > 2)); then
    printf '%s\n' 'Cheburcheck пропущен: нужно указать один или два IP.' >&2
    return 0
  fi
  check_chebur_ip "${ips[@]}" || printf '%s\n' 'Cheburcheck завершился с ошибкой. Установка может продолжиться.' >&2
}

check_dns_plan() {
  timeout 30 python3 - "$@" <<'GOWAVE_DNS'
import ipaddress
import re
import socket
import sys

def domain(value):
    name = value.lower().rstrip(".")
    labels = name.split(".")
    if len(name) > 253 or len(labels) < 2 or any(
        not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
        for label in labels
    ) or not any(c.isalpha() for c in labels[-1]):
        raise ValueError(f"Недопустимый домен: {value!r}")
    return name

def addresses(name):
    try:
        values = socket.getaddrinfo(name + ".", None, type=socket.SOCK_STREAM)
    except socket.gaierror as err:
        raise ValueError(f"Резолвер VPS не разрешил {name}: {err}") from err
    return {ipaddress.ip_address(row[4][0].split("%")[0]) for row in values}

def fmt(items):
    return ", ".join(sorted(map(str, items))) or "нет"

try:
    panel, sub = map(domain, sys.argv[1:3])
    if panel == sub:
        raise ValueError("Домены панели и подписок должны различаться.")
    expected = {ipaddress.ip_address(value) for value in sys.argv[3:]}
    if not expected or any(not ip.is_global or ip.is_multicast for ip in expected):
        raise ValueError("Укажите публичный IPv4 или IPv6 VPS.")
    for name in (panel, sub):
        actual = addresses(name)
        if actual != expected:
            raise ValueError(f"{name}: получено [{fmt(actual)}], ожидалось [{fmt(expected)}]. Проверьте A/AAAA и CDN.")
    print("DNS обоих доменов совпадает с указанными адресами VPS.")
except ValueError as exc:
    print(exc, file=sys.stderr)
    sys.exit(1)
GOWAVE_DNS
}

lock_installer() {
  local locker=/run/gowave-pro
  [[ ! -L "$locker" ]] || die 'Папка блокировки является симлинком.'
  install -d -m 0700 -- "$locker"
  [[ ! -L "$locker" && "$(stat -c '%u:%a' "$locker")" == 0:700 &&
     ! -L "$locker/install.lock" ]] || die 'Небезопасный путь блокировки.'
  [[ ! -e "$locker/install.lock" || -f "$locker/install.lock" ]] || die 'Неверный тип файла блокировки.'
  exec {lock_fd}>>"$locker/install.lock"
  flock -n "$lock_fd" || die 'Другой экземпляр GoWave Pro уже меняет этот VPS.'
}

phase_print() { printf '\n[GoWave Pro] %s\n' "$*"; }

# The automatic rollback boundary is intentionally before upstream starts.
rollback_preflight() {
  local p u enabled was_active id policy retries running nginx_active false_count=0
  phase_print "Возвращаю прежнее состояние до запуска установщика GoWave."
  if [[ -f $backup/moved-paths.txt ]]; then
    while IFS= read -r p; do
      [[ -e "$backup$p" || -L "$backup$p" ]] || continue
      if [[ -e "$p" || -L "$p" ]]; then
        printf 'Не перезаписываю существующий путь: %s\n' "$p" >&2
        false_count=$((false_count + 1))
      else
        mv -T -- "$backup$p" "$p" || false_count=$((false_count + 1))
      fi
    done < <(tac "$backup/moved-paths.txt")
  fi
  if [[ -f $backup/nginx-main-changed && -f $backup/nginx-original/nginx.conf ]]; then
    if [[ -f /etc/nginx/nginx.conf && ! -L /etc/nginx/nginx.conf ]]; then
      cp -p -- "$backup/nginx-original/nginx.conf" /etc/nginx/nginx.conf ||
        false_count=$((false_count + 1))
    else
      false_count=$((false_count + 1))
    fi
  fi
  systemctl daemon-reload || false_count=$((false_count + 1))
  if [[ -f $backup/unit-state.tsv ]]; then
    while IFS=$'\t' read -r u enabled was_active; do
      case "$enabled" in
        enabled) systemctl enable "$u" >/dev/null 2>&1 || false_count=$((false_count + 1)) ;;
        enabled-runtime) systemctl enable --runtime "$u" >/dev/null 2>&1 || false_count=$((false_count + 1)) ;;
      esac
      if [[ $was_active == active ]]; then
        systemctl start "$u" || false_count=$((false_count + 1))
      fi
    done <"$backup/unit-state.tsv"
  fi
  if [[ -f $backup/docker-state.tsv ]]; then
    while IFS=$'\t' read -r id policy retries running; do
      if [[ $policy == on-failure && $retries =~ ^[0-9]+$ && $retries != 0 ]]; then
        policy="on-failure:$retries"
      fi
      docker update --restart="$policy" "$id" >/dev/null ||
        false_count=$((false_count + 1))
      if [[ $running == true ]]; then
        docker start "$id" >/dev/null || false_count=$((false_count + 1))
      fi
    done <"$backup/docker-state.tsv"
  fi
  if [[ -f $backup/nginx-was-active ]]; then
    nginx -t && systemctl start nginx || false_count=$((false_count + 1))
  fi
  if (( false_count )); then
    printf 'Откат неполный (%d ошибок). Резервные файлы: %s\n' "$false_count" "$backup" >&2
    printf '%s\n' rollback-incomplete >"$backup/phase"
    return 1
  fi
  printf '%s\n' rolled-back >"$backup/phase"
  printf 'Предыдущее состояние возвращено. Журнал: %s\n' "$backup"
}

on_exit() {
  local rc=$?
  trap - EXIT INT TERM
  if (( rc != 0 )) && [[ -n ${backup:-} && ${rollback_enabled:-no} == yes ]]; then
    rollback_preflight || true
  elif (( rc != 0 )) && [[ -n ${backup:-} ]]; then
    printf 'Сбой после запуска установщика GoWave. Автооткат не выполняется; резервная папка: %s\n' "$backup" >&2
  fi
  [[ -z ${tmp:-} ]] || rm -rf -- "$tmp"
  exit "$rc"
}

runtime_domain() {
  local key=$1 value
  [[ $key == PANEL_DOMAIN || $key == SUB_PUBLIC_DOMAIN ]] || return 1
  [[ -f /opt/gowave/.env && ! -L /opt/gowave/.env ]] || return 1
  value=$(awk -v key="$key" 'index($0,key "=")==1 {print substr($0,length(key)+2); exit}' /opt/gowave/.env)
  [[ $value =~ ^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z0-9-]+$ && ${#value} -le 253 ]] ||
    return 1
  printf '%s\n' "$value"
}

runtime_panel_path() {
  local value
  [[ -f /opt/gowave/.env && ! -L /opt/gowave/.env ]] || return 1
  value=$(awk 'index($0,"PANEL_BASE_PATH=")==1 {print substr($0,17); exit}' /opt/gowave/.env)
  [[ $value =~ ^/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*/$ && ${#value} -le 512 ]] || return 1
  printf '%s\n' "$value"
}

open_install_receipt() {
  local spool=$tmp/.install-receipt
  (umask 077; : >"$spool") &&
    exec {receipt_read}<"$spool" &&
    exec {receipt_write}>"$spool" &&
    rm -- "$spool" || die 'Не удалось подготовить приватный канал для новых учётных данных.'
}

print_install_receipt() {
  local panel=$1 path=$2 sub=$3 input=$4 login='' password='' extra=''
  local -a lines
  lines=(
    '' '=== GoWave Pro: установка завершена ==='
    "Сайт: https://$panel/"
    "Панель: https://$panel$path"
    "Страница подписки: https://$sub/"
  )
  if IFS= read -r -u "$input" login && IFS= read -r -u "$input" password &&
     ! IFS= read -r -u "$input" extra && [[ -z $extra &&
       $login =~ ^admin_[a-f0-9]{10}$ && $password =~ ^Gw4-[a-f0-9]{40}$ ]]; then
    lines+=("Логин: $login" "Пароль: $password"
      'Сохраните данные в менеджере паролей. Не публикуйте пароль и полный адрес панели.')
  else
    lines+=('Новые учётные данные не получены. Для просмотра логина или смены пароля: gowave cli')
  fi
  printf '%s\n' "${lines[@]}" >/dev/tty
}

status_record() {
  local label=$1 outcome=ok
  shift
  if ! "$@" >/dev/null 2>&1; then outcome=failed; fi
  status_rows+="$label"$'\t'"$outcome"$'\n'
  if [[ $outcome == failed ]]; then status_errors=$((status_errors+1)); fi
}

status_listener() {
  local port=$1 bind=$2 sockets
  sockets=$(ss -Hltn "sport = :$port" 2>/dev/null) || return 1
  [[ -n $sockets ]] || return 1
  [[ $bind == any ]] || awk -v expected="127.0.0.1:$port" '
    $4 != expected {bad=1}
    END {exit (bad || !NR)}' <<<"$sockets"
}

status_node_firewall() {
  set -o pipefail
  nft -j list chain inet gowave_node_local input 2>/dev/null | python3 -c '
import json, sys
try:
    objects = json.load(sys.stdin)["nftables"]
    chain = any(row.get("chain", {}).get("hook") == "input"
                and row["chain"].get("type") == "filter" for row in objects)
    rules = [row["rule"]["expr"] for row in objects if "rule" in row]
    interface = {"match": {"op": "!=", "left": {"meta": {"key": "iifname"}}, "right": "lo"}}
    port = {"match": {"op": "==", "left": {"payload": {"protocol": "tcp", "field": "dport"}}, "right": 2222}}
    drop = {"drop": None}
    sys.exit(0 if chain and rules and [x for x in rules[0] if "counter" not in x] == [interface, port, drop] else 1)
except (KeyError, TypeError, ValueError):
    sys.exit(1)
'
}

runtime_app_port() {
  local value
  [[ -f /opt/gowave/.env && ! -L /opt/gowave/.env ]] || return 1
  value=$(awk 'index($0,"APP_PORT=")==1 {print substr($0,10); exit}' /opt/gowave/.env)
  [[ $value =~ ^[0-9]{1,5}$ ]] && (( 10#$value >= 1 && 10#$value <= 65535 )) || return 1
  printf '%d\n' "$((10#$value))"
}

status_https() {
  local host=$1 role=$2 response
  [[ -n $host ]] || return 1
  if [[ $role == panel ]]; then
    response=$(curl -q --noproxy '*' -fsS --max-time 8 --resolve "$host:443:127.0.0.1" \
      "https://$host/api/system/health" -o /dev/null -w '%{http_code}') || return 1
    [[ $response == 200 ]]
  else
    response=$(curl -q --noproxy '*' -sS --max-time 8 --resolve "$host:443:127.0.0.1" \
      -X OPTIONS -H "Origin: https://$host" -H 'Access-Control-Request-Method: GET' \
      -o /dev/null -w '%{http_code}' "https://$host/") || return 1
    [[ $response == 204 ]]
  fi
}

status_certificate() {
  timeout 10 python3 - "$1" <<'GOWAVE_CERTIFICATE'
import socket
import ssl
import sys
import time

# Only connect to the local Nginx endpoint, using the configured name for SNI.
try:
    with socket.create_connection(("127.0.0.1", 443), timeout=5) as conn:
        with ssl.create_default_context().wrap_socket(conn, server_hostname=sys.argv[1]) as tls:
            expires = ssl.cert_time_to_seconds(tls.getpeercert()["notAfter"])
    sys.exit(0 if expires > time.time() + 14 * 86400 else 1)
except (OSError, ValueError, KeyError):
    sys.exit(1)
GOWAVE_CERTIFICATE
}

# Inspect the actual TLS handshakes of managed 3x-ui HTTP vhosts.
# The VPN hostname is tested at the Nginx TLS backend, NOT as REALITY traffic.
xui_tls_report() {
  timeout 25 python3 - "$1" <<'GOWAVE_XUI_TLS'
import json
import os
import re
import socket
import ssl
import stat
import sys
import time

HTTP = "/etc/nginx/conf.d/gowave-xui-https.conf"
STREAM = "/etc/nginx/gowave-xui-stream.conf"
LIMIT = 128 * 1024
CHECKS = {}
MODE = "unknown"


def read_config(path):
    # Reject symlinks, special files, oversized or non-root-writable inputs.
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as f:
        info = os.fstat(f.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o022 or not 1 <= info.st_size <= LIMIT:
            raise ValueError("unsafe config")
        data = f.read(LIMIT + 1)
    if len(data) > LIMIT:
        raise ValueError("oversized config")
    return data.decode("utf-8")


def domain(name):
    labels = name.split(".")
    return len(name) <= 253 and len(labels) >= 2 and all(
        re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
        for label in labels
    ) and not labels[-1].isdigit()


def targets(http, stream):
    gateway = stream is not None
    address = "127.0.0.1:18444" if gateway else "443"
    names = []
    # Only the installer-generated vhost shape is recognised. Unknown
    # layouts fail rather than guessing which hostname or port to probe.
    for block in re.findall(r"^server \{\n(.*?)^\}", http, re.M | re.S):
        listens = re.findall(r"^[ \t]+listen[ \t]+([^;\n]+);[ \t]*$", block, re.M)
        tls = [line.split() for line in listens if "ssl" in line.split()]
        if not tls:
            continue
        if len(listens) != 1 or len(tls) != 1 or tls[0][0] != address:
            raise ValueError("unexpected listener")
        if "default_server" in tls[0]:
            if "ssl_reject_handshake on;" not in block:
                raise ValueError("unexpected default")
            continue
        host = re.findall(r"^[ \t]+server_name[ \t]+([^;\n]+);[ \t]*$", block, re.M)
        if len(host) != 1 or not domain(host[0]) or host[0] in names:
            raise ValueError("unexpected server name")
        names.append(host[0])
    if len(names) != (2 if gateway else 1):
        raise ValueError("unexpected hostname count")
    if not gateway:
        return "https", [("panel-public-tls", names[0], 443, False)]

    if "# GoWave Pro dedicated 3x-ui TLS ingress" not in stream or "map $ssl_preread_server_name $gowave_xui_tls_upstream {" not in stream:
        raise ValueError("unexpected stream")
    routes = re.findall(r"^[ \t]+([^\s;]+)[ \t]+127\.0\.0\.1:(18444|18443);[ \t]*$", stream, re.M)
    if len(routes) != 2 or set(routes) != {(names[0], "18444"), (names[1], "18443")}:
        raise ValueError("unexpected routes")
    return "https-gateway", [
        ("panel-public-tls", names[0], 443, False),
        ("panel-backend-tls", names[0], 18444, False),
        ("vpn-backend-tls", names[1], 18444, True),
    ]


def probe(name, port, require_h2):
    # A numeric loopback address prevents DNS, HTTP proxies and external traffic.
    try:
        ctx = ssl.create_default_context()
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        if require_h2:
            ctx.set_alpn_protocols(["h2"])
        with socket.create_connection(("127.0.0.1", port), timeout=4) as conn:
            with ctx.wrap_socket(conn, server_hostname=name) as tls:
                expires = ssl.cert_time_to_seconds(tls.getpeercert()["notAfter"])
                if expires <= time.time() + 14 * 86400:
                    return "expires-within-14-days"
                if require_h2 and tls.selected_alpn_protocol() != "h2":
                    return "http2-not-negotiated"
                return "ok"
    except ssl.SSLCertVerificationError:
        return "certificate-verification-failed"
    except (OSError, ValueError, KeyError):
        return "handshake-failed"


try:
    http = read_config(HTTP)
    try:
        stream = read_config(STREAM)
    except FileNotFoundError:
        stream = None
    MODE, checks = targets(http, stream)
    CHECKS["managed-config"] = "ok"
    for role, name, port, require_h2 in checks:
        CHECKS[role] = probe(name, port, require_h2)
except (OSError, UnicodeError, ValueError):
    CHECKS["managed-config"] = "missing-or-unrecognised"

report = {"schema": 1, "scope": "local-tls", "panel": "3x-ui", "mode": MODE, "checks": CHECKS}
if sys.argv[1] == "json":
    print(json.dumps(report, ensure_ascii=False, indent=2))
else:
    print("3x-ui: локальная TLS-диагностика. Не проверяет DNS, доступ извне или VPN-трафик.")
    print("В режиме шлюза VPN TLS проверяется на внутреннем Nginx, а не через REALITY.")
    for role, result in CHECKS.items():
        print(f"{'OK' if result == 'ok' else 'FAIL':5} {role:24} {result}")
    if MODE == "unknown":
        print("Управляемый HTTPS не распознан: возможен режим SSH или незавершённая установка.")
sys.exit(0 if CHECKS and all(v == "ok" for v in CHECKS.values()) else 1)
GOWAVE_XUI_TLS
}

status_renew_timer() {
  systemctl is-active --quiet certbot.timer ||
    systemctl is-active --quiet certbot-renew.timer
}

status_report() {
  local format=$1 panel sub port app_port
  (( EUID == 0 )) || die 'Для полной диагностики запустите --status с sudo.'
  command -v python3 >/dev/null || die 'Не найдена команда python3.'
  panel=$(runtime_domain PANEL_DOMAIN) || panel=''
  sub=$(runtime_domain SUB_PUBLIC_DOMAIN) || sub=''
  [[ -n $panel && -n $sub ]] || die 'Не найдена стандартная установка GoWave.'
  local status_rows='' status_errors=0
  status_record panel-service systemctl is-active --quiet gowave
  status_record node-service systemctl is-active --quiet gowave-node
  status_record nginx-service systemctl is-active --quiet nginx
  status_record nginx-config nginx -t
  status_record renew-timer status_renew_timer
  status_record public-tcp80 status_listener 80 any
  status_record public-tcp443 status_listener 443 any
  status_record node-management-firewall status_node_firewall
  app_port=$(runtime_app_port) || app_port=''
  status_record panel-loopback status_listener "${app_port:-0}" loopback
  for port in 8443 18443 18501 18502 18503; do
    status_record "loopback-tcp$port" status_listener "$port" loopback
  done
  status_record panel-https status_https "$panel" panel
  status_record subscription-https status_https "$sub" subscription
  status_record certificate-14-days openssl x509 -noout -checkend 1209600 \
    -in "/etc/letsencrypt/live/$panel/fullchain.pem"
  status_record panel-served-certificate-14-days status_certificate "$panel"
  status_record subscription-served-certificate-14-days status_certificate "$sub"
  if [[ $format == json ]]; then
    printf '%s' "$status_rows" | python3 -c 'import json,sys; print(json.dumps({"schema":1,"scope":"local","checks":dict(line.rstrip("\n").split("\t",1) for line in sys.stdin)},ensure_ascii=False,indent=2))'
  else
    printf 'GoWave: локальные проверки, не тест подключения клиента.\n%s' "$status_rows"
  fi
  (( status_errors == 0 ))
}

backup_tool() {
  command -v python3 >/dev/null || die 'Не найдена команда python3.'
  timeout 240 python3 - "$@" <<'GOWAVE_BACKUP'
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path
import hashlib
import json
import os
import re
import secrets
import shutil
import sqlite3
import stat
import sys
import tarfile
import tempfile

ROOT = Path("/var/backups/gowave-pro")
SOURCE = Path("/opt/gowave/gowave.db")
FILES = {
    "panel.env": "/opt/gowave/.env",
    "node.env": "/opt/gowave-node/.env",
    "subscriptions.env": "/opt/gowave-subpage/.env",
    "subscriptions.compose.yml": "/opt/gowave-subpage/docker-compose.yml",
    "nginx-main.conf": "/etc/nginx/nginx.conf",
    "nginx-gowave.conf": "/etc/nginx/conf.d/gowave.conf",
    "nginx-stream.conf": "/etc/nginx/gowave-stream.conf",
    "gowave.service": "/etc/systemd/system/gowave.service",
    "gowave-node.service": "/etc/systemd/system/gowave-node.service",
}
LIMIT = 2 * 1024**3
DISK_RESERVE = 128 * 1024**2

def require_disk(path, needed):
    if shutil.disk_usage(path).free < needed + DISK_RESERVE:
        raise ValueError("недостаточно свободного места для проверки или восстановления копии")

def plain_file(path):
    return not path.is_symlink() and path.is_file() and path.resolve() == path.absolute()

def db_check(path):
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=5)) as db:
        db.execute("PRAGMA query_only=ON")
        if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise ValueError("SQLite quick_check: invalid database")

def archive_hash(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()

def verify_bundle(path, expected=None):
    if not plain_file(path) or not 1 <= path.stat().st_size <= LIMIT:
        raise ValueError("архив отсутствует, является ссылкой или превышает 2 ГиБ")
    if expected is None:
        sidecar = Path(str(path) + ".sha256")
        if not plain_file(sidecar) or sidecar.stat().st_size > 100:
            raise ValueError("нужен соседний файл .sha256")
        expected = sidecar.read_text(encoding="ascii").strip()
    if not re.fullmatch(r"[a-f0-9]{64}", expected) or archive_hash(path) != expected:
        raise ValueError("SHA-256 архива не совпадает")
    seen = set()
    meta = None
    with tempfile.TemporaryDirectory(prefix="gowave-verify.") as directory:
        db_path = Path(directory) / "gowave.db"
        with tarfile.open(path, "r|gz") as archive:
            for entry in archive:
                if (entry.name not in {*FILES, "gowave.db", "manifest.json"}
                    or entry.name in seen or not entry.isfile()
                    or entry.size > (LIMIT if entry.name == "gowave.db" else 2 * 1024**2)):
                    raise ValueError("архив содержит недопустимый элемент")
                seen.add(entry.name)
                if entry.name in {"gowave.db", "manifest.json"}:
                    handle = archive.extractfile(entry)
                    if handle is None:
                        raise ValueError("архив неполон")
                    with handle:
                        if entry.name == "manifest.json":
                            meta = json.load(handle)
                        else:
                            require_disk(db_path.parent, entry.size)
                            with db_path.open("xb") as target:
                                shutil.copyfileobj(handle, target, 1024**2)
        if not isinstance(meta, dict) or meta.get("format") != 1 or meta.get("files") != sorted(seen - {"manifest.json"}):
            raise ValueError("манифест не соответствует архиву")
        if not {"gowave.db", "panel.env", "manifest.json"}.issubset(seen):
            raise ValueError("в архиве нет базы или конфигурации панели")
        db_check(db_path)

def private_backup_dir():
    if os.geteuid() != 0:
        raise ValueError("нужны права root")
    os.umask(0o077)
    ROOT.mkdir(mode=0o700, exist_ok=True)
    identity = ROOT.lstat()
    if ROOT.resolve() != ROOT or not stat.S_ISDIR(identity.st_mode) or identity.st_uid != 0 or stat.S_IMODE(identity.st_mode) != 0o700:
        raise ValueError("каталог резервных копий должен принадлежать root и иметь права 0700")


def prepare_restore(path):
    private_backup_dir()
    sidecar = Path(str(path) + ".sha256")
    if not plain_file(sidecar) or sidecar.stat().st_size > 100:
        raise ValueError("нужен соседний файл .sha256")
    expected = sidecar.read_text(encoding="ascii").strip()
    if not plain_file(path) or not 1 <= path.stat().st_size <= LIMIT:
        raise ValueError("неподходящий размер или тип файла")
    with tempfile.TemporaryDirectory(prefix=".restore-", dir=ROOT) as directory:
        stage = Path(directory)
        frozen = stage / "verified.tar.gz"
        require_disk(stage, path.stat().st_size)
        shutil.copyfile(path, frozen)
        verify_bundle(frozen, expected)
        output = stage / "files"
        output.mkdir(mode=0o700)
        with tarfile.open(frozen, "r|gz") as archive:
            for entry in archive:
                if entry.name not in {*FILES, "gowave.db", "manifest.json"} or not entry.isfile():
                    raise ValueError("неожиданный файл в архиве")
                handle = archive.extractfile(entry)
                if handle is None:
                    raise ValueError("архив неполон")
                with handle:
                    require_disk(output, entry.size)
                    with (output / entry.name).open("xb") as target:
                        shutil.copyfileobj(handle, target, 1024**2)
        final = ROOT / ("restore-" + secrets.token_hex(8))
        os.rename(output, final)
    print(f"Файлы для восстановления: {final}. Действующая установка не изменена.")


def make_bundle():
    if os.geteuid() != 0:
        raise ValueError("запустите --backup с sudo")
    if not plain_file(SOURCE) or not plain_file(Path(FILES["panel.env"])):
        raise ValueError("нужна стандартная установка GoWave с SQLite")
    if not 1 <= SOURCE.stat().st_size <= LIMIT:
        raise ValueError("SQLite превышает предел резервного копирования")
    private_backup_dir()
    label = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ") + "-" + secrets.token_hex(4)
    final = ROOT / f"gowave-{label}.tar.gz"
    with tempfile.TemporaryDirectory(prefix=".staging-", dir=ROOT) as directory:
        stage = Path(directory)
        db_path = stage / "gowave.db"
        with closing(sqlite3.connect(SOURCE.as_uri() + "?mode=ro", uri=True, timeout=5)) as source, \
             closing(sqlite3.connect(db_path, timeout=5)) as dest:
            source.backup(dest, pages=256, sleep=0.1)
        db_check(db_path)
        names = {"gowave.db"}
        for label, src in FILES.items():
            path = Path(src)
            if plain_file(path):
                if path.stat().st_size > 2 * 1024**2:
                    raise ValueError(f"слишком большой файл: {label}")
                shutil.copyfile(path, stage / label)
                names.add(label)
        (stage / "manifest.json").write_text(json.dumps({"format":1, "files":sorted(names)}), encoding="utf-8")
        draft = stage / "archive.tar.gz"
        with tarfile.open(draft, "w:gz", compresslevel=3) as archive:
            for label in sorted(names | {"manifest.json"}):
                archive.add(stage / label, arcname=label, recursive=False)
        digest = archive_hash(draft)
        verify_bundle(draft, digest)
        os.chmod(draft, 0o600)
        stamp = stage / "archive.sha256"
        stamp.write_text(digest + "\n", encoding="ascii")
        os.replace(stamp, Path(str(final) + ".sha256"))
        os.replace(draft, final)
    print(f"Архив и SHA-256: {final}")

try:
    if sys.argv[1] == "create":
        make_bundle()
    elif sys.argv[1] == "prepare":
        prepare_restore(Path(sys.argv[2]).absolute())
    elif sys.argv[1] == "verify":
        verify_bundle(Path(sys.argv[2]).absolute())
        print("SHA-256, состав архива и SQLite quick_check: OK")
    else:
        raise ValueError("неизвестный режим")
except (OSError, ValueError, tarfile.TarError, sqlite3.Error) as err:
    print(f"Резервная копия: {err}", file=sys.stderr)
    sys.exit(1)
GOWAVE_BACKUP
}

make_free_domains() {
  local zone=${2:-sslip.io}
  case "$zone" in sslip.io|xip.nz) ;; *) return 1 ;; esac
  python3 - "$1" "$zone" <<'GW_FREE_DOMAINS'
import ipaddress
import secrets
import sys
try:
    ip = ipaddress.IPv4Address(sys.argv[1])
    if not ip.is_global or ip.is_multicast:
        raise ValueError("нужен публичный IPv4")
except ValueError as exc:
    print(f"Автодомены: {exc}", file=sys.stderr)
    sys.exit(1)
tail = f"{secrets.token_hex(4)}-{str(ip).replace('.', '-')}.{sys.argv[2]}"
print(f"panel-{tail} sub-{tail}")
GW_FREE_DOMAINS
}

find_free_domains() {
  local public_ip=$1 zone generated panel sub
  for zone in sslip.io xip.nz; do
    generated=$(make_free_domains "$public_ip" "$zone") || return 1
    read -r panel sub <<<"$generated"
    printf 'Проверяю DNS случайных имён в %s...\n' "$zone"
    if check_dns_plan "$panel" "$sub" "$public_ip"; then
      GW_PRO_PANEL=$panel
      GW_PRO_SUB=$sub
      return 0
    fi
    printf '%s: пара имён не прошла проверку DNS.\n' "$zone" >&2
  done
  return 1
}

select_install_domains() {
  local selection public_ip panel sub default_choice=2
  [[ ${mode:-install} == replace ]] && default_choice=1
  GW_PRO_DOMAIN_PRESET=no
  while :; do
    printf '%s\n' 'Домены панели и подписок:' \
      '  1. Свои два домена.' \
      '  2. Бесплатные случайные поддомены с проверкой DNS (sslip.io, затем xip.nz).' \
      '  0. Отмена.'
    read -r -p "Выберите 1, 2 или 0 [$default_choice]: " selection || die 'Не удалось прочитать вариант доменов.'
    case "${selection:-$default_choice}" in
      0) printf 'Отменено.\n'; exit 0 ;;
      1)
        read -r -p 'Домен панели и ноды: ' panel || die 'Домен не введён.'
        read -r -p 'Домен подписок: ' sub || die 'Домен не введён.'
        read -r -p 'Публичный IP VPS (если есть A и AAAA, два адреса через пробел): ' -a gw_ips ||
          die 'IP VPS не введён.'
        if (( ${#gw_ips[@]} < 1 || ${#gw_ips[@]} > 2 )); then
          printf '%s\n' 'Укажите один или два IP VPS.' >&2
          continue
        fi
        panel=${panel,,}
        panel=${panel%.}
        sub=${sub,,}
        sub=${sub%.}
        if [[ $panel == *. || $sub == *. ]] ||
           ! check_dns_plan "$panel" "$sub" "${gw_ips[@]}"; then
          printf '%s\n' 'Свои домены не прошли проверку DNS. Проверьте имена и записи A/AAAA.' >&2
          continue
        fi
        GW_PRO_PANEL=$panel
        GW_PRO_SUB=$sub
        break ;;
      2)
        printf '%s\n' 'Случайные имена содержат публичный IPv4 и зависят от стороннего DNS и лимитов Let’s Encrypt.'
        read -r -p 'Публичный IPv4 этого VPS: ' public_ip || die 'IP VPS не введён.'
        if ! find_free_domains "$public_ip"; then
          printf '%s\n' 'Рабочая пара не найдена. Повторите попытку, укажите свои домены или отмените установку.' >&2
          continue
        fi
        gw_ips=("$public_ip")
        break ;;
      *) printf '%s\n' 'Неизвестный вариант доменов.' >&2 ;;
    esac
  done
  GW_PRO_DOMAIN_PRESET=yes
  printf 'Панель: %s\nПодписки: %s\n' "$GW_PRO_PANEL" "$GW_PRO_SUB"
  printf '%s\n' 'DNS совпадает. Доступность портов извне и выпуск TLS этой проверкой не подтверждаются.'
  export GW_PRO_PANEL GW_PRO_SUB GW_PRO_DOMAIN_PRESET
}

happ_catalog_list() {
  printf '%s\n' \
    '  1. RoscomVPN DEFAULT — RU/BY напрямую; остальное по правилам профиля.' \
    '  2. RoscomVPN WHITELIST — ограниченный прямой доступ по спискам профиля.' \
    '  3. PinRouting DEFAULT — раздельная маршрутизация и фильтрация рекламы.' \
    '  4. PinRouting WHITELIST — ограниченный прямой доступ по спискам профиля.' \
    '  5. PinRouting BASIC — базовые правила для системных уведомлений.' \
    '  6. Happ selective VPN (Kemko) — выбранные сервисы через VPN, остальное напрямую.'
}

happ_catalog_entry() {
  local roscom='hydraponique/roscomvpn-routing/ee85a8a19b7cc55ac56e39f4894750d5c6a654ac'
  local pin='pincetgore/PinRouting/715dcce5ed2f572d70d1cc94d575e6325ec8a7b7'
  local kemko='kemko/happ-routing/3d9fb28e8b9795677112dc6207d4f2e5e1a10377'
  case "$1" in
    1) printf '%s %s\n' "$roscom/HAPP/DEFAULT.JSON" a81bce4f88da3cd782b8e93f3df3e76b32dc18ee167e8fab92442a3ffc9e7e21 ;;
    2) printf '%s %s\n' "$roscom/HAPP/WHITELIST.JSON" 9875ab2e59e522d07764f80279ede680438433169e6fb9227f30fc5dd35d0b76 ;;
    3) printf '%s %s\n' "$pin/HAPP/DEFAULT.JSON" 1f8a182f9f3e8587af7d836f5534c8fd5534b558cb3b5baa966599f73179c26b ;;
    4) printf '%s %s\n' "$pin/HAPP/WHITELIST.JSON" 611114888c83522795f5e4a7901f80314504a76ef4d8bd1e4542ee385f8ac553 ;;
    5) printf '%s %s\n' "$pin/HAPP/BASIC.JSON" 0ff660f0afa0da59022d1ae644af42c1843f4a13f6ef91fbe29b1a376fe052a7 ;;
    6) printf '%s %s\n' "$kemko/happ-routing.json" 858be331c51458bd3280c7147cf2213768955b820c07a1f6dd8f8e5be3539046 ;;
    *) return 1 ;;
  esac
}

fetch_happ_catalog_profile() {
  local selection=$1 output=$2 entry relative digest
  entry=$(happ_catalog_entry "$selection") || die 'Неизвестный профиль каталога Happ.'
  read -r relative digest <<<"$entry"
  (umask 077; curl -q --proto '=https' -fsS --connect-timeout 10 --max-time 40 --retry 1 \
    --max-filesize 65536 -o "$output" "https://raw.githubusercontent.com/$relative") ||
    die 'Не удалось получить профиль Happ. Службы не изменены.'
  printf '%s  %s\n' "$digest" "$output" | sha256sum --check --status ||
    die 'Контрольная сумма профиля Happ не совпала. Службы не изменены.'
}

select_mihomo_template() {
  local choice file digest
  local base='https://raw.githubusercontent.com/CatFeth/mihomo-templates/4916a252891d9a73a20a8f3258518804c9eb2553/subscriptions-templates'
  mihomo_template_list
  read -r -p 'Выберите 1–4 [1]: ' choice || die 'Не удалось прочитать выбор Mihomo.'
  GW_PRO_MIHOMO_NAME=''
  GW_PRO_MIHOMO_FILE=''
  case "${choice:-1}" in
    1) ;;
    2) GW_PRO_MIHOMO_NAME='CatFeth Quantum Direct'; file=q-direct.yaml
       digest=b3be3c2ff8fd78db92a97e84509a1e3b01af2a1d5fcae316b2087d4dc147d144 ;;
    3) GW_PRO_MIHOMO_NAME='CatFeth Quantum Proxy'; file=q-proxy.yaml
       digest=faf32e83597dfc97c4128aad338cd11c9c635fd0ba3a34e4f9f7fa4c855049 ;;
    4) GW_PRO_MIHOMO_NAME='CatFeth Quantum Direct iOS'; file=q-direct-ios.yaml
       digest=77a5843e2eb1ec50a5f0bd6f27f1a80993be18497802d85990f874da9e13e9c8 ;;
    *) die 'Неизвестный шаблон Mihomo.' ;;
  esac
  if [[ -n $GW_PRO_MIHOMO_NAME ]]; then
    GW_PRO_MIHOMO_FILE="$tmp/gw-mihomo.yaml"
    phase_print "Получаю шаблон $GW_PRO_MIHOMO_NAME у автора."
    (umask 077; curl -q --proto '=https' -fsS --connect-timeout 10 --max-time 40 --retry 1 \
      --max-filesize 65536 -o "$GW_PRO_MIHOMO_FILE" "$base/$file") ||
      die 'Не удалось получить шаблон Mihomo. Службы не изменены.'
    printf '%s  %s\n' "$digest" "$GW_PRO_MIHOMO_FILE" | sha256sum --check --status ||
      die 'Контрольная сумма шаблона Mihomo не совпала. Службы не изменены.'
    grep -qx 'proxies:' "$GW_PRO_MIHOMO_FILE" &&
      grep -qx 'proxy-groups:' "$GW_PRO_MIHOMO_FILE" &&
      grep -qx 'rules:' "$GW_PRO_MIHOMO_FILE" ||
      die 'Полученный YAML не похож на шаблон Mihomo. Службы не изменены.'
  fi
  export GW_PRO_MIHOMO_FILE GW_PRO_MIHOMO_NAME
}

select_install_profiles() {
  local choice catalog_choice custom=''
  printf '%s\n' 'Профиль ресурсов панели:' \
    '  1. Экономный: 2 фоновых работника, опрос ноды 30 с, кеш 512 (по умолчанию).' \
    '  2. Штатный: настройки GoWave без изменений.'
  read -r -p 'Выберите 1 или 2 [1]: ' choice || die 'Не удалось прочитать профиль ресурсов.'
  case "${choice:-1}" in
    1) GW_PRO_RESOURCE_PROFILE=light ;;
    2) GW_PRO_RESOURCE_PROFILE=standard ;;
    *) die 'Неизвестный профиль ресурсов.' ;;
  esac

  happ_mode_list
  read -r -p 'Выберите 1–6 [1]: ' choice || die 'Не удалось прочитать выбор маршрутизации.'
  case "${choice:-1}" in
    1) GW_PRO_ROUTE_MODE=default ;;
    2) GW_PRO_ROUTE_MODE=full ;;
    3) GW_PRO_ROUTE_MODE=lan ;;
    4) GW_PRO_ROUTE_MODE=ru ;;
    5)
      printf '%s\n' 'Используйте доверенный экспорт: его правила будут переданы клиентам Happ.'
      read -r -p 'Путь к файлу на VPS: ' custom || die 'Не указан путь к экспорту.'
      [[ -n $custom ]] || die 'Не указан путь к экспорту.'
      GW_PRO_ROUTE_MODE=custom ;;
    6)
      happ_catalog_list
      read -r -p 'Выберите профиль каталога 1–6: ' catalog_choice || die 'Профиль не выбран.'
      phase_print 'Получаю и проверяю только выбранный профиль Happ.'
      custom="$tmp/gw-happ-catalog.json"
      fetch_happ_catalog_profile "$catalog_choice" "$custom"
      GW_PRO_ROUTE_MODE=custom ;;
    *) die 'Неизвестный пресет маршрутизации.' ;;
  esac
  GW_PRO_ROUTE_HELPER="$tmp/gw-happ-routing.py"
  GW_PRO_ROUTE_LINK="$tmp/gw-happ-routing.link"
  if [[ $GW_PRO_ROUTE_MODE != default ]]; then
    (umask 077; python3 "$GW_PRO_ROUTE_HELPER" profile "$GW_PRO_ROUTE_MODE" "$custom" >"$GW_PRO_ROUTE_LINK") ||
      die 'Профиль Happ не прошёл проверку, службы не изменены.'
  fi
  export GW_PRO_RESOURCE_PROFILE GW_PRO_ROUTE_MODE GW_PRO_ROUTE_HELPER GW_PRO_ROUTE_LINK
  printf 'Профиль панели: %s. Маршрутизация Happ: %s.\n' "$GW_PRO_RESOURCE_PROFILE" "$GW_PRO_ROUTE_MODE"
}

happ_mode_list() {
  printf '%s\n' 'Маршрутизация подписок Happ (остальные клиенты без изменений):' \
    '  1. Штатная: ничего не менять (по умолчанию).' \
    '  2. Весь трафик через VPN.' \
    '  3. Частные адреса напрямую, остальное через VPN.' \
    '  4. Домены .ru, .su, .рф и частные адреса напрямую, остальное через VPN.' \
    '  5. Свой локальный экспорт Happ (JSON или файл со ссылкой happ://routing/…).' \
    '  6. Выбрать готовый именованный профиль из каталога.'
}

mihomo_template_list() {
  printf '%s\n' 'Шаблон подписки Mihomo (выбор Happ сохраняется отдельно):' \
    '  1. Штатный шаблон GoWave (по умолчанию).' \
    '  2. CatFeth Quantum Direct — остальное напрямую.' \
    '  3. CatFeth Quantum Proxy — остальное через VPN.' \
    '  4. CatFeth Quantum Direct iOS — вариант для Mihomo-совместимых приложений на iOS.'
}

list_routing_profiles() {
  happ_mode_list
  printf '\n%s\n' 'Каталог Happ (пункт 6):'
  happ_catalog_list
  printf '\n'
  mihomo_template_list
}

emit_happ_helper() {
  cat <<'GW_HAPP_PROFILE'
import base64
import copy
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit, unquote

NAME = "GoWave Pro Happ Routing"
PREFIX = "happ://routing/onadd/"
LOCAL = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10"]
LISTS = ("DirectSites", "DirectIp", "ProxySites", "ProxyIp", "BlockSites", "BlockIp")

def make_profile(mode):
    if mode not in {"full", "lan", "ru"}:
        raise ValueError("неизвестный пресет")
    profile = {key: [] for key in LISTS}
    profile.update(Name="GoWave Pro Routing", GlobalProxy="true", RemoteDns="", DomesticDns="",
                   Geoipurl="", Geositeurl="", DnsHosts={}, DomainStrategy="AsIs", FakeDNS="false")
    if mode in {"lan", "ru"}:
        profile["DirectIp"] = list(LOCAL)
    if mode == "ru":
        profile["DirectSites"] = ["domain:ru", "domain:su", "domain:xn--p1ai"]
    return profile

def unique_object(items):
    result = {}
    for key, value in items:
        if key in result:
            raise ValueError("в JSON повторяются имена полей")
        result[key] = value
    return result

def load_profile(path):
    if not path.is_file() or path.stat().st_size > 65536:
        raise ValueError("нужен локальный файл Happ JSON или deeplink не больше 64 КиБ")
    text = path.read_text(encoding="utf-8-sig").strip()
    if text.startswith("happ://routing/"):
        match = re.fullmatch(r"happ://routing/(?:add|onadd)/([^\s]+)", text)
        if not match:
            raise ValueError("неизвестный формат ссылки Happ")
        data = unquote(match[1])
        text = base64.b64decode(data + "=" * (-len(data) % 4), altchars=b"-_", validate=True).decode("utf-8")
    return json.loads(text, object_pairs_hook=unique_object)

def validate_profile(profile):
    if not isinstance(profile, dict) or not isinstance(profile.get("Name"), str) or not 1 <= len(profile["Name"].strip()) <= 100:
        raise ValueError("профиль Happ должен содержать Name")
    global_proxy = profile.get("GlobalProxy")
    if type(global_proxy) is not bool and global_proxy not in ("true", "false"):
        raise ValueError("профиль Happ должен содержать GlobalProxy")
    if not any(key in profile for key in LISTS):
        raise ValueError("не найдено полей маршрутизации Happ")
    for key in LISTS:
        if key in profile and (not isinstance(profile[key], list) or not all(isinstance(v, str) and v for v in profile[key])):
            raise ValueError("некорректный список правил Happ")
    for key in ("Geoipurl", "Geositeurl"):
        value = profile.get(key, "")
        if not isinstance(value, str):
            raise ValueError("некорректный адрес геоданных")
        if value:
            url = urlsplit(value)
            if url.scheme != "https" or not url.hostname or url.username or url.password:
                raise ValueError("геоданные в профиле могут указывать только на HTTPS без учётных данных")

def encode_profile(profile):
    validate_profile(profile)
    compact = json.dumps(profile, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()
    link = PREFIX + base64.b64encode(compact).decode("ascii")
    if len(link) > 7600:
        raise ValueError("профиль слишком большой для заголовка подписки (лимит 7600 байт)")
    return link

def happ_specific(rule):
    conditions = rule.get("conditions")
    if not isinstance(conditions, list) or len(conditions) != 1 or not isinstance(conditions[0], dict):
        return False
    cond = conditions[0]
    return (str(cond.get("headerName", "")).lower() == "user-agent"
            and cond.get("operator") == "STARTS_WITH"
            and str(cond.get("value", "")).lower() == "happ/")

def merge_header(mods, link):
    headers = mods.get("headers")
    if headers is None:
        mods["headers"] = {"routing": link}
    elif isinstance(headers, list):
        if not all(isinstance(row, dict) and isinstance(row.get("key"), str) and isinstance(row.get("value"), str) for row in headers):
            raise ValueError("некорректный формат массива заголовков GoWave")
        mods["headers"] = [row for row in headers if row["key"].lower() != "routing"] + [{"key":"routing","value":link}]
    elif isinstance(headers, dict):
        mods["headers"] = {name:value for name,value in headers.items() if name.lower() != "routing"}
        mods["headers"]["routing"] = link
    else:
        raise ValueError("неизвестный формат заголовков GoWave")

def prepare_rules(settings, link):
    response = settings.get("response", {})
    old = response.get("responseRules")
    uuid = response.get("uuid")
    if not isinstance(uuid, str) or not uuid or not isinstance(old, dict) or old.get("version") != "1":
        raise ValueError("не найдены стандартные настройки SRR GoWave")
    body = copy.deepcopy(old)
    rules = body.get("rules")
    if not isinstance(rules, list) or not all(isinstance(row, dict) for row in rules):
        raise ValueError("не найден список правил SRR")
    fallback = next((i for i,row in enumerate(rules) if row.get("enabled") and row.get("conditions") == []), None)
    if fallback is None or rules[fallback].get("responseType") not in {"XRAY_BASE64", "XRAY_JSON"}:
        raise ValueError("не найден стандартный резервный ответ подписки")
    names = [i for i,row in enumerate(rules) if row.get("name") == NAME]
    matches = [i for i,row in enumerate(rules) if row.get("enabled") and happ_specific(row)]
    if len(matches) > 1 or len(names) > 1 or (names and names != matches):
        raise ValueError("правило Happ неоднозначно; SRR не изменены")
    if matches:
        i = matches[0]
        if i >= fallback or rules[i].get("responseType") not in {"XRAY_BASE64", "XRAY_JSON"}:
            raise ValueError("правило Happ не является активным ответом Xray")
        row = rules[i]
    else:
        row = copy.deepcopy(rules[fallback])
        row.update(name=NAME, description="GoWave Pro Happ subscription routing",
                   operator="AND", conditions=[{"headerName":"user-agent","operator":"STARTS_WITH",
                                                "value":"Happ/","caseSensitive":False}])
        rules.insert(fallback, row)
    mods = row.get("responseModifications")
    if mods is None:
        mods = row["responseModifications"] = {}
    if not isinstance(mods, dict):
        raise ValueError("неизвестный формат модификаций SRR")
    merge_header(mods, link)
    return {"uuid":uuid,"responseRules":body}, row["name"]

def check_rule(settings, name, link):
    for row in settings["response"]["responseRules"]["rules"]:
        if row.get("name") != name or not row.get("enabled") or not happ_specific(row):
            continue
        headers = row.get("responseModifications", {}).get("headers", {})
        if isinstance(headers, list):
            headers = dict((item["key"], item["value"]) for item in headers)
        if isinstance(headers, dict) and headers.get("routing") == link:
            return
    raise ValueError("GoWave не подтвердил заголовок routing")

def main(argv):
    action = argv[1]
    if action == "profile":
        mode = argv[2]
        print(encode_profile(load_profile(Path(argv[3])) if mode == "custom" else make_profile(mode)))
    elif action == "check":
        link = encode_profile(load_profile(Path(argv[2])))
        print(f"Профиль Happ подходит: заголовок routing занимает {len(link)} из 7600 байт.")
    elif action == "prepare":
        link = Path(argv[2]).read_text(encoding="ascii").strip()
        body, name = prepare_rules(json.load(sys.stdin), link)
        Path(argv[3]).write_text(name, encoding="utf-8")
        print(json.dumps(body, separators=(",", ":"), ensure_ascii=False))
    elif action == "verify":
        link = Path(argv[2]).read_text(encoding="ascii").strip()
        name = Path(argv[3]).read_text(encoding="utf-8")
        check_rule(json.load(sys.stdin), name, link)
    else:
        raise ValueError("неизвестная операция маршрутизации")

if __name__ == "__main__":
    try:
        main(sys.argv)
    except (OSError, ValueError, UnicodeError, KeyError, TypeError) as err:
        print(f"Маршрутизация Happ: {err}", file=sys.stderr)
        sys.exit(1)
GW_HAPP_PROFILE
}

supports_install_os() {
  case "$1:$2" in
    debian:12|ubuntu:24.04|ubuntu:26.04) return 0 ;;
    *) return 1 ;;
  esac
}

fetch_verified_bootstrap() {
  local url=$1 digest=$2 out=$3
  curl -q --proto '=https' --proto-redir '=https' -fLsS \
    --connect-timeout 15 --max-time 120 --retry 2 -o "$out" "$url" &&
    printf '%s  %s\n' "$digest" "$out" | sha256sum --check --status &&
    sh -n "$out" || die "Не удалось получить или проверить закреплённый установщик: ${out##*/}."
}

run_packaged_preflight() {
  local asset digest arch
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64; digest=8b546fbd030164fcd1547ae653c8af4779f2633f163fe10474fd37d848075781 ;;
    aarch64|arm64) arch=arm64; digest=c3886da939cf0ccd5601e4f1e463961de727d7cc9de3bdddd090e3c0fa8fe97c ;;
    *) die 'Готовая сборка поддерживает Linux amd64 и arm64.' ;;
  esac
  asset="$tmp/gowave-preflight-linux-$arch"
  curl -q --proto '=https' --proto-redir '=https' -fLsS \
    --connect-timeout 15 --max-time 120 --max-filesize 10485760 --retry 2 -o "$asset" \
    "https://github.com/bantly56/gowave-pro-installer/releases/download/preflight-v1.0.3/gowave-preflight-linux-$arch" ||
    die 'Не удалось скачать готовую проверку сервера.'
  printf '%s  %s\n' "$digest" "$asset" | sha256sum --check --status ||
    die 'Контрольная сумма готовой сборки не совпала. Ничего не запускаю.'
  local preflight_action=check
  [[ ${mode:-install} != replace ]] || preflight_action=check-replace
  chmod 0700 -- "$asset" && "$asset" "$preflight_action" ||
    die 'Предварительная проверка сборкой не пройдена. Текущие службы не остановлены.'
  verified_preflight_asset=$asset
  verified_preflight_digest=$digest
}

check_archived_host_preflight() {
  printf '%s  %s\n' "$verified_preflight_digest" "$verified_preflight_asset" | sha256sum --check --status &&
    "$verified_preflight_asset" check || die 'После сохранения старой панели проверка чистого хоста не пройдена; возвращаю старое состояние.'
}

# Pin the release files independently of the remote checksum manifest.
prepare_verified_panel_release() {
  local arch binary_sha frontend_sha base file digest
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64; binary_sha=3cb47dd51cc79e9bbbd62d1cb91418a3fcb5176ea6be60061589dcddff0b25a7 ;;
    aarch64|arm64) arch=arm64; binary_sha=7675df8cefc951fd15f3e1573306ab7a1310302f9a6f9d93df65dc32f489ed2e ;;
    *) die 'GoWave поддерживает Linux amd64 и arm64.' ;;
  esac
  frontend_sha=7c80e98030ab60b59128041fa9a8c6379dd3555a4acf3d428e6364c433709804
  base='https://github.com/aaaSaZaN/gowave/releases/download/v1.5.0'
  if [[ ${GW_PRO_PANEL_CHANNEL:-stable} == dev ]]; then
    case "$arch" in
      amd64) binary_sha=5b72d449ec120ba5485eaaa042f370cf20f034c42b5b9621cdd4e2c2b3ef1499 ;;
      arm64) binary_sha=b68df07709d7dcedbf0730a2de5accd3a103b644998f1b3a5e12c7bb8684ed45 ;;
    esac
    frontend_sha=5e7cc2d20c2777a38fbda52ea65a63ed2c95a0379f53badfa399042673e81bae
    base='https://github.com/bantly56/gowave-pro-installer/releases/download/gowave-preview-644e7af'
  fi
  GW_PRO_PANEL_RELEASE="$tmp/verified-panel-release"
  (umask 077; mkdir -- "$GW_PRO_PANEL_RELEASE") || die 'Не удалось создать каталог релиза GoWave.'
  for file in "gowave-linux-$arch" gowave-frontend.tar.gz; do
    digest=$binary_sha
    [[ $file != gowave-frontend.tar.gz ]] || digest=$frontend_sha
    curl -q --proto '=https' --proto-redir '=https' -fLsS \
      --connect-timeout 15 --max-time 180 --max-filesize 104857600 --retry 2 \
      -o "$GW_PRO_PANEL_RELEASE/$file" "$base/$file" ||
      die "Не удалось получить закреплённый файл GoWave: $file. Службы не остановлены."
    printf '%s  %s\n' "$digest" "$GW_PRO_PANEL_RELEASE/$file" | sha256sum --check --status ||
      die "Контрольная сумма GoWave не совпала: $file. Службы не остановлены."
    printf '%s  %s\n' "$digest" "$file" >> "$GW_PRO_PANEL_RELEASE/SHA256SUMS"
  done
  export GW_PRO_PANEL_RELEASE
}

prepare_verified_bootstraps() {
  GW_PRO_NODE_BOOTSTRAP=$tmp/gowave-node-bootstrap.sh
  fetch_verified_bootstrap \
    'https://raw.githubusercontent.com/aaaSaZaN/gowave-node/0a51760c177e5b80dd0f04393294947925b9d42c/install.sh' \
    '105fc519dddcde0a063a4e937e3e6706fbc34cd9a746c5b805ed8b8c209103bd' "$GW_PRO_NODE_BOOTSTRAP"
  GW_PRO_DOCKER_BOOTSTRAP=$tmp/docker-bootstrap.sh
  if ! command -v docker >/dev/null || ! docker compose version >/dev/null 2>&1; then
    fetch_verified_bootstrap \
      'https://raw.githubusercontent.com/docker/docker-install/8ad27bd3ac871feabe62f1d926c4067800c1732f/install.sh' \
      '77f623a9f23857ebc45a50e37696fc406e3a60bda4ef17399444f792ecf8895d' "$GW_PRO_DOCKER_BOOTSTRAP"
  fi
  export GW_PRO_NODE_BOOTSTRAP GW_PRO_DOCKER_BOOTSTRAP
}

check_resolute_packages() {
  [[ "${ID:-}:${VERSION_ID:-}" == ubuntu:26.04 ]] || return 0
  phase_print 'Ubuntu 26.04: проверяю пакеты перед установкой.'
  command -v apt-get >/dev/null || die 'В Ubuntu 26.04 не найден apt-get.'
  LC_ALL=C apt-get -o APT::Update::Error-Mode=any update ||
    die 'Не удалось обновить индексы APT. Службы GoWave не изменены.'
  LC_ALL=C apt-get -s install nginx libnginx-mod-stream certbot nftables jq >/dev/null ||
    die 'Не удалось разрешить пакеты GoWave. Проверьте источники Ubuntu 26.04 и наличие компонента universe. Службы GoWave не изменены.'
}

choose_panel() {
  local choice
  GW_PRO_PANEL_CHANNEL=stable
  while :; do
    printf '%s\n' 'Какую панель установить?' '  1. GoWave stable (по умолчанию)' '  2. 3x-ui' '  3. GoWave Preview (dev-644e7af; для тестов)' '  0. Выход' >&2
    read -r -p 'Выберите [1]: ' choice || return 1
    case "$choice" in
      1|'') selected_panel=gowave; return 0 ;;
      2) selected_panel=3xui; return 0 ;;
      3) selected_panel=gowave; GW_PRO_PANEL_CHANNEL=dev; return 0 ;;
      0) return 1 ;;
      *) printf '%s\n' 'Введите 1, 2, 3 или 0.' >&2 ;;
    esac
  done
}

# Cache only the exact pinned executable. A cache entry is never executed in place.
module_cache_dir() {
  local dir cache=/var/cache/gowave-pro
  (( EUID == 0 )) || return 1
  for dir in / /var /var/cache; do
    [[ -d $dir && ! -L $dir && $(stat -c '%u:%a' -- "$dir") =~ ^0:(755|750|700)$ ]] || return 1
  done
  if [[ ! -e $cache && ! -L $cache ]]; then
    (umask 077; mkdir -- "$cache") 2>/dev/null || :
  fi
  [[ -d $cache && ! -L $cache && $(stat -c '%u:%a' -- "$cache") == 0:700 ]] || return 1
  printf '%s\n' "$cache"
}

module_cache_read() {
  local entry=$1 target=$2 digest=$3 size
  [[ -f $entry && ! -L $entry && $(stat -c '%u:%a:%h' -- "$entry") == 0:700:1 ]] || return 1
  size=$(stat -c '%s' -- "$entry") || return 1
  [[ $size =~ ^[0-9]+$ ]] && (( size > 0 && size <= 20971520 )) || return 1
  cp -- "$entry" "$target" || return 1
  printf '%s  %s\n' "$digest" "$target" | sha256sum --check --status
}

module_cache_write() {
  local cache=$1 entry=$2 asset=$3 stage
  stage=$(umask 077; mktemp -- "$cache/.3xui.XXXXXXXX") || return 1
  # Never follow a pre-existing entry or chmod it. Publish by atomic rename.
  if ! install -m 0700 -- "$asset" "$stage" || ! mv -fT -- "$stage" "$entry"; then
    rm -f -- "$stage"
    return 1
  fi
}

run_packaged_3xui() {
  local arch digest asset cache entry
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64; digest=b34f3daf3f2867f3a36fd3612071710636fdcea16156accba685110617d53cb5 ;;
    aarch64|arm64) arch=arm64; digest=1ce3cb6b9521730dfa7419536aea914269bf85d2ba10029f09eb6d284812f16e ;;
    *) die 'Режим 3x-ui поддерживает Linux amd64 и arm64.' ;;
  esac
  asset="$tmp/gowave-3xui"
  cache=$(module_cache_dir) || cache=''
  entry="$cache/3xui-$arch-$digest"
  if [[ -n $cache ]] && module_cache_read "$entry" "$asset" "$digest"; then
    :
  else
    curl -q --proto '=https' --proto-redir '=https' -fLsS \
      --connect-timeout 15 --max-time 120 --max-filesize 20971520 --retry 2 -o "$asset" \
      "https://github.com/bantly56/gowave-pro-installer/releases/download/3xui-module-v1.1.5/gowave-3xui-linux-$arch" ||
      die 'Не удалось скачать модуль 3x-ui; проверенной локальной копии нет.'
    printf '%s  %s\n' "$digest" "$asset" | sha256sum --check --status ||
      die 'Контрольная сумма модуля 3x-ui не совпала. Модуль не запущен.'
    if [[ -n $cache ]]; then
      module_cache_write "$cache" "$entry" "$asset" || printf '%s\n' 'Не удалось сохранить локальную копию модуля 3x-ui.' >&2
    fi
  fi
  chmod 0700 -- "$asset" || die 'Не удалось подготовить модуль 3x-ui.'
  if [[ ${1:-} == --status || ${1:-} == --repair-plan || ${1:-} == --backup || ${1:-} == --verify-backup || ${1:-} == --prepare-restore ]]; then
    "$asset" "$@"
  else
    "$asset" || die 'Установка 3x-ui не подтверждена.'
  fi
}

install_xray_editor() {
  local arch sha source parent target stage
  case "$(uname -m)" in
    x86_64|amd64) arch=amd64; sha=db220a4083242b371c2a42feb833e011bab73ff6ca0e46cd3f9958e3fb3c8727 ;;
    aarch64|arm64) arch=arm64; sha=e5921301117e8a2d03e36c067483afd576fc855d7a1edd0d06a364106a2b1007 ;;
    *) printf '%s\n' 'Редактор поддерживает Linux amd64 и arm64.' >&2; return 1 ;;
  esac
  parent=/usr/local/bin
  target=$parent/gowave-xray-editor
  [[ -d $parent && ! -L $parent && $(stat -c '%u:%a' -- "$parent") =~ ^0:(755|750|700)$ ]] ||
    { printf '%s\n' 'Небезопасный каталог для редактора.' >&2; return 1; }
  if [[ -e $target || -L $target ]]; then
    [[ -f $target && ! -L $target && -x $target ]] &&
      printf '%s  %s\n' "$sha" "$target" | sha256sum --check --status && return 0
    printf '%s\n' 'Существующий редактор не совпадает с этой сборкой. Файл не заменён.' >&2
    return 1
  fi
  source="$tmp/gowave-xray-editor"
  curl -q --proto '=https' --proto-redir '=https' -fLsS --connect-timeout 10 --max-time 45 \
    --max-filesize 15728640 --retry 1 -o "$source" \
    "https://github.com/bantly56/gowave-pro-installer/releases/download/xray-editor-v1.0.0/gowave-xray-editor-linux-$arch" ||
    return 1
  printf '%s  %s\n' "$sha" "$source" | sha256sum --check --status || {
    printf '%s\n' 'Контрольная сумма редактора не совпала. Ничего не установлено.' >&2
    return 1
  }
  stage=$(mktemp -d -- "$parent/.gowave-editor.XXXXXXXX") || return 1
  if ! install -m 0755 -- "$source" "$stage/editor" || ! ln -T -- "$stage/editor" "$target"; then
    rm -f -- "$stage/editor"
    rmdir -- "$stage"
    return 1
  fi
  rm -f -- "$stage/editor"
  rmdir -- "$stage"
}

print_editor_hint() {
  printf '%s\n' \
    'Xray Config Studio установлен. Служба не запущена; публичный порт не открыт.' \
    'С ПК: ssh -t -o ExitOnForwardFailure=yes -L 127.0.0.1:17892:127.0.0.1:17892 root@IP_ВАШЕГО_VPS gowave-xray-editor' \
    'В браузере: http://127.0.0.1:17892/'
}

resource_report() {
  command -v python3 >/dev/null || die 'Не найдена команда python3.'
  timeout 10 python3 - "$1" <<'GOWAVE_RESOURCES'
import json
import os
import shutil
import sys
from pathlib import Path

try:
    mem = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        key, _, value = line.partition(":")
        if key in ("MemTotal", "MemAvailable", "SwapTotal", "SwapFree"):
            mem[key] = int(value.split()[0]) // 1024
    cpu = os.cpu_count()
    if not cpu or not {"MemTotal", "MemAvailable", "SwapTotal", "SwapFree"} <= mem.keys():
        raise ValueError
    load = os.getloadavg()
    disks = {}
    for label, path in (("root", "/"), ("var", "/var"), ("opt", "/opt")):
        d = shutil.disk_usage(path)
        v = os.statvfs(path)
        disks[label] = {"total_mib": d.total // 1024**2, "available_mib": d.free // 1024**2,
                        "free_inodes": v.f_favail}
    warnings = []
    if load[0] >= cpu:
        warnings.append("load-at-or-above-logical-cpus")
    if mem["MemAvailable"] < 128:
        warnings.append("available-memory-below-128-mib")
    for label, disk in disks.items():
        if disk["available_mib"] < 512:
            warnings.append(label + "-disk-below-512-mib")
        if disk["free_inodes"] < 1000:
            warnings.append(label + "-free-inodes-below-1000")
    result = {"schema": 1, "scope": "local-host-snapshot", "logical_cpus": cpu,
              "load_average": list(load), "memory_mib": mem, "filesystems": disks,
              "warnings": warnings}
except (OSError, ValueError, KeyError):
    print("Ресурсы: локальные показатели недоступны.", file=sys.stderr)
    sys.exit(1)
if sys.argv[1] == "json":
    print(json.dumps(result, indent=2))
else:
    print("Ресурсы VPS (локальный снимок, не тест производительности VPN)")
    print(f"Логических CPU: {cpu}; Load average 1/5/15 мин: " + " / ".join(f"{n:.2f}" for n in load))
    print(f"RAM доступно: {mem['MemAvailable']} из {mem['MemTotal']} МиБ; swap свободно: {mem['SwapFree']} из {mem['SwapTotal']} МиБ")
    for label, disk in disks.items():
        print(f"{label}: доступно {disk['available_mib']} из {disk['total_mib']} МиБ, свободных inode: {disk['free_inodes']}")
    print("Предупреждения: " + (", ".join(warnings) if warnings else "нет по осторожным порогам"))
GOWAVE_RESOURCES
}

usage() {
  cat <<'HELP'
GoWave Pro: панель, локальная нода и подписки за Nginx
  sudo bash gowave-pro.sh         Выбор GoWave или 3x-ui и установка на чистый VPS
  bash gowave-pro.sh --check     Проверка VPS без установки
  bash gowave-pro.sh --resources [--json]  Локальный снимок CPU/RAM/swap/диска
  bash gowave-pro.sh --check-dns PANEL SUB VPS_IP [VPS_IP_2]  Проверка A/AAAA
  bash gowave-pro.sh --check-ip VPS_IP [VPS_IP_2]  Сверка IP со списками Cheburcheck
  sudo bash gowave-pro.sh --check-replace  Предпросмотр замены, без изменений
  sudo bash gowave-pro.sh --replace-panels Только GoWave: чистая установка вместо распознанных панелей
  sudo bash gowave-pro.sh --test-renewal  Пробное продление только сертификата GoWave
  sudo bash gowave-pro.sh --status [--json]  Локальная диагностика GoWave
  sudo bash gowave-pro.sh --manage          Меню обслуживания установленной панели
  sudo bash gowave-pro.sh --audit-gowave [--json]  Проверка защиты GoWave
  sudo bash gowave-pro.sh --backup-list [--json]  Список приватных копий обеих панелей
  sudo bash gowave-pro.sh --snapshot-config     Копия управляемых конфигов и TLS-ключей
  sudo bash gowave-pro.sh --verify-config-snapshot DIR  Проверка снимка конфигурации
  bash gowave-pro.sh --network-report [--json]  Локальные сетевые параметры
  sudo bash gowave-pro.sh --restart-panel      Перезапуск распознанной панели с подтверждением
  sudo bash gowave-pro.sh --status-3xui [--json]  Локальная диагностика 3x-ui
  sudo bash gowave-pro.sh --tls-3xui [--json]  Проверка реально отдаваемых TLS-сертификатов 3x-ui
  sudo bash gowave-pro.sh --install-xray-editor  Установка локального редактора Xray
  sudo bash gowave-pro.sh --repair-plan-3xui [--json]  Предпросмотр ремонта 3x-ui без изменений
  sudo bash gowave-pro.sh --backup-3xui              Согласованная копия базы SQLite 3x-ui
  sudo bash gowave-pro.sh --verify-backup-3xui DIR   Проверка сохранённой копии 3x-ui
  sudo bash gowave-pro.sh --prepare-restore-3xui DIR  Подготовка отдельной базы 3x-ui без подмены
  sudo bash gowave-pro.sh --migration-check-3xui DIR [--json]  Проверка копии перед переносом в GoWave
  sudo bash gowave-pro.sh --backup           Копия SQLite и конфигурации
  sudo bash gowave-pro.sh --verify-backup FILE  Проверка архива и .sha256
  sudo bash gowave-pro.sh --prepare-restore FILE  Извлечь проверенную копию отдельно
  bash gowave-pro.sh --list-routing-profiles  Показать варианты Happ и Mihomo
  bash gowave-pro.sh --list-happ-profiles    Показать готовые профили Happ
  bash gowave-pro.sh --check-happ-profile FILE  Проверить локальный JSON или файл со ссылкой Happ
  bash gowave-pro.sh --help      Справка

Для Debian 12, Ubuntu 24.04 и Ubuntu 26.04. Нужны два DNS-имени этого VPS
(панель + нода на одном домене, подписки на другом) и TCP 80/443.
На обоих доменах отключите CDN-прокси. TLS выпускается и продлевается через Certbot.
HELP
}

managed_panel_kind() {
  local gw=0 xui=0
  if [[ -f /opt/gowave/.env && ! -L /opt/gowave/.env &&
        -f /opt/gowave/gowave.db && ! -L /opt/gowave/gowave.db &&
        -f /opt/gowave/gowave-server && ! -L /opt/gowave/gowave-server ]] &&
      grep -Fxq 'GOWAVE_PROXY=nginx-stream' /opt/gowave/.env; then
    gw=1
  fi
  if [[ -f /etc/x-ui/x-ui.db && ! -L /etc/x-ui/x-ui.db &&
        -f /etc/systemd/system/x-ui.service && ! -L /etc/systemd/system/x-ui.service &&
        -f /usr/local/x-ui/gowave-local-guard && ! -L /usr/local/x-ui/gowave-local-guard ]] &&
      grep -Fxq 'ExecStartPre=/usr/local/x-ui/gowave-local-guard --guard-local' /etc/systemd/system/x-ui.service; then
    xui=1
  fi
  case "$gw:$xui" in
    1:0) printf 'gowave\n' ;;
    0:1) printf '3xui\n' ;;
    1:1) printf 'multiple\n' ;;
    *) printf 'unknown\n' ;;
  esac
}

backup_catalog() {
  timeout 20 python3 - "$1" <<'GOWAVE_BACKUP_LIST'
from pathlib import Path
import json
import re
import stat
import sys

sets = (
    ("gowave", Path("/var/backups/gowave-pro"), r"gowave-[0-9]{8}T[0-9]{6}Z-[a-f0-9]{8}\.tar\.gz", False),
    ("3xui", Path("/var/backups/gowave-3xui"), r"3xui-[0-9]{8}T[0-9]{6}Z-[a-z0-9_]{8}", True),
    ("config", Path("/var/backups/gowave-config"), r"config-[0-9]{8}T[0-9]{6}Z-[a-f0-9]{8}", True),
)
rows, unavailable = [], []
def safe(path, directory=False):
    info=path.lstat()
    return (stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode)) and info.st_uid==0 and not info.st_mode&0o077 and path.resolve()==path

for kind, root, pattern, directory in sets:
    try:
        if not safe(root, True):
            unavailable.append(kind)
            continue
        for path in root.iterdir():
            if not re.fullmatch(pattern, path.name):
                continue
            try:
                if not safe(path, directory):
                    continue
                if kind=="gowave":
                    size=path.stat().st_size
                    present=safe(Path(str(path)+".sha256"))
                elif kind=="3xui":
                    size=(path/"x-ui.db").stat().st_size if safe(path/"x-ui.db") else 0
                    present=safe(path/"x-ui.db.sha256")
                else:
                    size=sum(f.stat().st_size for f in path.iterdir() if safe(f))
                    present=safe(path/"manifest.json") and safe(path/"manifest.sha256")
                rows.append({"kind":kind,"name":path.name,"bytes":size,"metadata_present":present})
            except OSError:
                rows.append({"kind":kind,"name":path.name,"bytes":None,"metadata_present":False})
    except FileNotFoundError:
        if root.is_symlink(): unavailable.append(kind)
    except OSError:
        unavailable.append(kind)
rows.sort(key=lambda r:r["name"],reverse=True)
report={"schema":1,"scope":"local-backup-catalog","backups":rows,"unavailable":unavailable}
if sys.argv[1]=="json":
    print(json.dumps(report,indent=2))
else:
    print("Локальные копии (наличие метаданных не означает проверку SHA-256):")
    for r in rows:
        print(r["kind"],r["name"],r["bytes"],"bytes; metadata:", "ok" if r["metadata_present"] else "missing")
    if not rows: print("Копий в стандартных каталогах не найдено.")
    if unavailable: print("Недоступные или небезопасные каталоги:", ", ".join(unavailable))
sys.exit(1 if unavailable else 0)
GOWAVE_BACKUP_LIST
}

network_report() {
  timeout 10 python3 - "$1" <<'GOWAVE_NETWORK_REPORT'
from pathlib import Path
import json
import sys

fields={
    "tcp_congestion_control":"/proc/sys/net/ipv4/tcp_congestion_control",
    "available_congestion_controls":"/proc/sys/net/ipv4/tcp_available_congestion_control",
    "default_qdisc":"/proc/sys/net/core/default_qdisc",
    "ipv4_forwarding":"/proc/sys/net/ipv4/ip_forward",
    "ipv6_forwarding":"/proc/sys/net/ipv6/conf/all/forwarding",
}
values={}
for label,path in fields.items():
    try:
        values[label]=Path(path).read_text().strip()[:256]
    except OSError:
        values[label]=None
report={"schema":1,"scope":"local-network-settings","settings":values,
        "bbr_available":"bbr" in (values["available_congestion_controls"] or "").split()}
if sys.argv[1]=="json": print(json.dumps(report,indent=2))
else:
    print("Сетевые параметры VPS (без изменения настроек). Это не замер скорости.")
    for key,value in values.items(): print(key,":",value if value is not None else "н/д")
    print("BBR доступен среди загруженных алгоритмов:", "да" if report["bbr_available"] else "не подтверждено")
GOWAVE_NETWORK_REPORT
}

config_snapshot_tool() {
  timeout 120 python3 - "$@" <<'GOWAVE_CONFIG_SNAPSHOT'
from datetime import datetime, timezone
from pathlib import Path
import hashlib
import json
import os
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT=Path("/var/backups/gowave-config")
LIMIT=2*1024**2
MAP={
    "gowave":{
        "panel.env":"/opt/gowave/.env","node.env":"/opt/gowave-node/.env",
        "subpage.env":"/opt/gowave-subpage/.env","subpage.compose.yml":"/opt/gowave-subpage/docker-compose.yml",
        "panel.service":"/etc/systemd/system/gowave.service",
        "panel-hardening.conf":"/etc/systemd/system/gowave.service.d/90-unprivileged.conf",
        "node.service":"/etc/systemd/system/gowave-node.service",
        "node-firewall.conf":"/etc/systemd/system/gowave-node.service.d/90-gowave-loopback.conf",
        "update.service":"/etc/systemd/system/gowave-update.service","update.path":"/etc/systemd/system/gowave-update.path",
        "nginx-main.conf":"/etc/nginx/nginx.conf","nginx-panel.conf":"/etc/nginx/conf.d/gowave.conf",
        "nginx-stream.conf":"/etc/nginx/gowave-stream.conf",
    },
    "3xui":{
        "panel.env":"/etc/default/x-ui","panel.service":"/etc/systemd/system/x-ui.service",
        "nginx-main.conf":"/etc/nginx/nginx.conf","nginx-panel.conf":"/etc/nginx/conf.d/gowave-xui-https.conf",
        "nginx-stream.conf":"/etc/nginx/gowave-xui-stream.conf",
        "renew.service":"/etc/systemd/system/gowave-xui-certbot.service",
        "renew.timer":"/etc/systemd/system/gowave-xui-certbot.timer",
    },
}
CERTROOT={"gowave":Path("/etc/letsencrypt"),"3xui":Path("/var/lib/gowave-xui-https/config")}

def directory(path,private=True):
    s=path.lstat()
    if path.resolve()!=path or not stat.S_ISDIR(s.st_mode) or s.st_uid!=0 or s.st_mode&(0o077 if private else 0o022):
        raise ValueError("unsafe directory")

def safe_read(path,private=False):
    if path.resolve(strict=True)!=path:
        raise ValueError("unexpected symlink")
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),"rb") as f:
        info=os.fstat(f.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid!=0 or info.st_mode&(0o077 if private else 0o022)
                or not 1<=info.st_size<=LIMIT):
            raise ValueError("unsafe file")
        data=f.read(LIMIT+1)
        if len(data)!=info.st_size: raise ValueError("changed file")
    return data

def save(folder,name,data):
    with (folder/name).open("xb") as f:
        f.write(data)
    return {"name":name,"bytes":len(data),"sha256":hashlib.sha256(data).hexdigest()}

def check_pair(cert,key):
    # Compare public keys only; never print any key content.
    commands=(["openssl","x509","-in",str(cert),"-pubkey","-noout"],
              ["openssl","pkey","-in",str(key),"-pubout"])
    outputs=[subprocess.run(args,check=True,capture_output=True,timeout=5).stdout for args in commands]
    if not outputs[0] or outputs[0]!=outputs[1]: raise ValueError("certificate mismatch")

def snapshot(kind):
    files=MAP[kind]
    directory(ROOT.parent,False)
    ROOT.mkdir(mode=0o700,exist_ok=True)
    directory(ROOT)
    if shutil.disk_usage(ROOT).free<64*1024**2: raise ValueError("low disk")
    with tempfile.TemporaryDirectory(prefix=".staging-",dir=ROOT) as temp:
        folder=Path(temp)
        records=[]; missing=[]
        for label,source in files.items():
            path=Path(source)
            if not path.exists() and not path.is_symlink():
                missing.append(label); continue
            data=safe_read(path)
            records.append({**save(folder,label,data),"source":source})
        if "panel.service" in missing or (kind=="gowave" and "panel.env" in missing):
            raise ValueError("missing managed configuration")
        if "nginx-panel.conf" not in missing:
            data=(folder/"nginx-panel.conf").read_text()
            certs=re.findall(r"^[ \t]*ssl_certificate[ \t]+([^;\s]+);[ \t]*$",data,re.M)
            keys=re.findall(r"^[ \t]*ssl_certificate_key[ \t]+([^;\s]+);[ \t]*$",data,re.M)
            certroot=CERTROOT[kind]
            def lineages(values,leaf):
                result=set()
                for value in values:
                    path=Path(value); lineage=path.parent.name
                    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9.-]{0,252}",lineage) or path!=certroot/"live"/lineage/leaf:
                        raise ValueError("unrecognised certificate path")
                    result.add(lineage)
                return result
            names=lineages(certs,"fullchain.pem")
            if names!=lineages(keys,"privkey.pem") or not 1<=len(names)<=4:
                raise ValueError("certificate paths incomplete")
            for idx,lineage in enumerate(sorted(names),1):
                for code,leaf in (("cert","fullchain"),("key","privkey")):
                    live=certroot/"live"/lineage/(leaf+".pem")
                    resolved=live.resolve(strict=True)
                    if resolved.parent!=certroot/"archive"/lineage or not re.fullmatch(leaf+r"[0-9]+\.pem",resolved.name):
                        raise ValueError("unexpected certificate target")
                    label=f"tls-{idx}-{code}.pem"
                    records.append({**save(folder,label,safe_read(resolved)),"source":str(live)})
                check_pair(folder/f"tls-{idx}-cert.pem",folder/f"tls-{idx}-key.pem")
        manifest={"schema":1,"kind":kind,"files":records,"missing":missing}
        raw=json.dumps(manifest,ensure_ascii=False,indent=2).encode()
        save(folder,"manifest.json",raw)
        save(folder,"manifest.sha256",(hashlib.sha256(raw).hexdigest()+"\n").encode())
        verify(folder,staging=True)
        name="config-"+datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")+"-"+secrets.token_hex(4)
        final=ROOT/name
        os.rename(folder,final)
    print("Снимок конфигурации сохранён:",final)
    print("Содержит секреты и может содержать TLS-ключи. Не публикуйте. База и ACME-аккаунт не входят.")

def verify(folder,staging=False):
    if folder.parent!=ROOT or (not staging and not re.fullmatch(r"config-[0-9]{8}T[0-9]{6}Z-[a-f0-9]{8}",folder.name)):
        raise ValueError("unexpected snapshot path")
    directory(ROOT);directory(folder)
    raw=safe_read(folder/"manifest.json",True)
    if safe_read(folder/"manifest.sha256",True)!=(hashlib.sha256(raw).hexdigest()+"\n").encode():
        raise ValueError("manifest checksum")
    m=json.loads(raw)
    if m["schema"]!=1 or m["kind"] not in MAP or not 1<=len(m["files"])<=40:
        raise ValueError("manifest format")
    seen=set()
    for r in m["files"]:
        name=r["name"]
        if (name not in MAP[m["kind"]] and not re.fullmatch(r"tls-[1-4]-(cert|key)\.pem",name)) or name in seen:
            raise ValueError("unexpected entry")
        seen.add(name)
        data=safe_read(folder/name,True)
        if len(data)!=r["bytes"] or hashlib.sha256(data).hexdigest()!=r["sha256"]:
            raise ValueError("file checksum")
    if {p.name for p in folder.iterdir()}!=seen|{"manifest.json","manifest.sha256"}:
        raise ValueError("unexpected snapshot contents")
    if "panel.service" not in seen or (m["kind"]=="gowave" and "panel.env" not in seen):
        raise ValueError("incomplete snapshot")
    for idx in range(1,5):
        cert,key=f"tls-{idx}-cert.pem",f"tls-{idx}-key.pem"
        if (cert in seen)!=(key in seen): raise ValueError("incomplete TLS pair")
        if cert in seen: check_pair(folder/cert,folder/key)
    if not staging: print("Снимок конфигурации: SHA-256 и пары TLS проверены. Рабочие файлы не изменены.")

try:
    os.umask(0o077)
    if sys.argv[1]=="create": snapshot(sys.argv[2])
    else: verify(Path(sys.argv[2]))
except (OSError,ValueError,TypeError,KeyError,RuntimeError,subprocess.SubprocessError):
    print("Снимок конфигурации не создан или не прошёл проверку. Проверьте права, место и управляемые файлы.",file=sys.stderr)
    sys.exit(1)
GOWAVE_CONFIG_SNAPSHOT
}

restart_managed_panel() {
  local kind=$1 unit answer
  [[ -t 0 && -t 1 ]] || die 'Перезапуск требует интерактивного SSH.'
  case "$kind" in gowave) unit=gowave.service ;; 3xui) unit=x-ui.service ;; *) die 'Не распознана единственная управляемая панель.' ;; esac
  printf 'Будет перезапущена только %s. Возможен краткий перерыв работы и подключений.\n' "$unit"
  read -r -p 'Введите RESTART PANEL: ' answer || return 0
  [[ $answer == 'RESTART PANEL' ]] || { printf 'Отменено.\n'; return 0; }
  lock_installer
  [[ $(managed_panel_kind) == "$kind" ]] || die 'Установка изменилась. Перезапуск отменён.'
  systemctl restart "$unit" || die 'Службу не удалось перезапустить.'
  systemctl is-active --quiet "$unit" || die 'После перезапуска служба не активна. Проверьте диагностику.'
  printf 'Служба активна. Для полной проверки выполните диагностику панели; это не подтверждает VPN-трафик.\n'
}

migration_check_3xui() {
  timeout 90 python3 - "$1" "$2" <<'GOWAVE_MIGRATION_CHECK'
from pathlib import Path
from collections import Counter
from contextlib import closing
import hashlib
import json
import os
import re
import sqlite3
import stat
import sys
import uuid

root = Path("/var/backups/gowave-3xui")
report = {"schema": 1, "scope": "3xui-to-gowave-preflight", "checked": False,
          "inbounds": 0, "clients": 0, "protocols": {}, "blockers": {}, "warnings": {}}
blockers, warnings, protocols = Counter(), Counter(), Counter()

def private(path, directory=False):
    info = path.lstat()
    wanted = stat.S_ISDIR if directory else stat.S_ISREG
    if path.resolve(strict=True) != path or not wanted(info.st_mode) or info.st_uid != 0 or info.st_mode & 0o077:
        raise ValueError("unsafe path")
    return info

try:
    folder = Path(sys.argv[1])
    if folder.parent != root or not re.fullmatch(r"3xui-[0-9]{8}T[0-9]{6}Z-[a-z0-9_]{8}", folder.name):
        raise ValueError("expected backup")
    private(root, True)
    private(folder, True)
    if {p.name for p in folder.iterdir()} != {"x-ui.db", "x-ui.db.sha256"}:
        raise ValueError("expected backup files")
    db_file, checksum = folder / "x-ui.db", folder / "x-ui.db.sha256"
    if not 0 < private(db_file).st_size <= 2 * 1024**3 or private(checksum).st_size != 65:
        raise ValueError("invalid backup size")
    with db_file.open("rb") as f:
        sha = hashlib.file_digest(f, "sha256").hexdigest()
    if checksum.read_bytes() != (sha + "\n").encode():
        raise ValueError("backup checksum")
    emails, subscriptions = set(), set()
    with closing(sqlite3.connect(db_file.as_uri()+"?mode=ro&immutable=1", uri=True, timeout=4)) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        db.execute("PRAGMA query_only=ON")
        if db.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise ValueError("database integrity")
        query = """
          SELECT protocol, CASE WHEN length(settings)<=2097152 THEN settings ELSE NULL END
          FROM inbounds LIMIT 10001
        """
        for protocol, raw in db.execute(query):
            report["inbounds"] += 1
            if report["inbounds"] > 10000:
                raise ValueError("too many inbounds for preview")
            if protocol not in ("vless", "trojan", "shadowsocks"):
                blockers["unsupported-protocol"] += 1
                protocols["other"] += 1
            else:
                protocols[protocol] += 1
            try:
                clients = json.loads(raw)["clients"]
                if not isinstance(clients, list):
                    raise ValueError("invalid clients")
            except (TypeError, ValueError, KeyError):
                blockers["invalid-inbound-settings"] += 1
                continue
            for client in clients:
                report["clients"] += 1
                if report["clients"] > 100000:
                    raise ValueError("too many clients for preview")
                if not isinstance(client, dict):
                    blockers["invalid-client"] += 1
                    continue
                for key, seen, issue in (("email", emails, "duplicate-email"), ("subId", subscriptions, "duplicate-subscription-id")):
                    value = client.get(key, "")
                    if not isinstance(value, str):
                        blockers["invalid-client-fields"] += 1
                    elif value:
                        if value in seen:
                            warnings[issue] += 1
                        seen.add(value)
                expiry = client.get("expiryTime", 0)
                if type(expiry) is not int:
                    blockers["invalid-expiry"] += 1
                elif expiry < 0:
                    blockers["deferred-expiry"] += 1
                if protocol == "vless":
                    try:
                        uuid.UUID(client.get("id", ""))
                    except (ValueError, TypeError, AttributeError):
                        blockers["invalid-vless-uuid"] += 1
                if protocol in ("trojan", "shadowsocks") and not isinstance(client.get("password"), str):
                    blockers["invalid-password-field"] += 1
    report["checked"] = True
except (OSError, sqlite3.Error, ValueError, TypeError, RuntimeError):
    blockers["backup-or-schema-not-verified"] += 1

report["blockers"] = dict(blockers)
report["warnings"] = dict(warnings)
report["protocols"] = dict(protocols)
if sys.argv[2] == "json":
    print(json.dumps(report, indent=2))
else:
    print("3x-ui → GoWave: предварительная проверка копии, без импорта.")
    print(f"Входы: {report['inbounds']}; клиенты: {report['clients']}; протоколы: {dict(protocols)}")
    print("Блокеры:", dict(blockers) or "нет по проверенным признакам")
    print("Предупреждения:", dict(warnings) or "нет по проверенным признакам")
    print("Импортёр GoWave требует отдельной настройки нод, хостов, логинов, IP-лимитов и панели. Этот отчёт не гарантирует перенос.")
sys.exit(0 if report["checked"] and not blockers else 1)
GOWAVE_MIGRATION_CHECK
}

audit_owned_tree() {
  local path=$1 result
  [[ -e $path && ! -L $path ]] || return 1
  result=$(timeout 10 find -P "$path" -xdev \( -type l -o ! -user root -o -perm /022 \) -print -quit) || return 1
  [[ -z $result ]]
}

audit_gowave() {
  local format=$1
  (( EUID == 0 )) || die 'Запустите --audit-gowave с sudo.'
  [[ $(managed_panel_kind) == gowave ]] || die 'Не распознана единственная управляемая установка GoWave.'
  local status_rows='' status_errors=0
  local property expected
  status_record root-owned-install test "$(LC_ALL=C stat -c '%F:%G:%u:%a' -- /opt/gowave)" = 'directory:gowave:0:1770'
  status_record root-owned-binary audit_owned_tree /opt/gowave/gowave-server
  status_record private-environment test "$(stat -c '%u:%a' -- /opt/gowave/.env)" = '0:640'
  status_record frontend-dist-present test -d /opt/gowave/frontend/dist
  status_record frontend-protected audit_owned_tree /opt/gowave/frontend
  while IFS='=' read -r property expected; do
    status_record "systemd-$property" test "$(systemctl show gowave.service --property="$property" --value 2>/dev/null)" = "$expected"
  done <<'POLICY'
User=gowave
Group=gowave
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateDevices=yes
PrivateTmp=yes
MemoryDenyWriteExecute=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictSUIDSGID=yes
LockPersonality=yes
POLICY
  status_record update-watcher systemctl is-active --quiet gowave-update.path
  status_record management-firewall status_node_firewall
  if [[ $format == json ]]; then
    printf '%s' "$status_rows" | python3 -c 'import json,sys; print(json.dumps({"schema":1,"scope":"local-hardening","checks":dict(line.rstrip("\n").split("\t",1) for line in sys.stdin)},indent=2))'
  else
    printf 'GoWave: проверка прав и действующих защит systemd, без изменения сервера. Это не полный аудит уязвимостей.\n%s' "$status_rows"
  fi
  (( status_errors == 0 ))
}

manage_existing_panel() {
  local kind=$1 choice option target script="${BASH_SOURCE[0]}"
  [[ $kind == gowave || $kind == 3xui ]] || die 'Не распознана единственная управляемая панель. Ничего не меняю.'
  [[ -f $script && -t 0 && -t 1 ]] || die 'Для меню скачайте скрипт в файл и запустите в SSH-терминале.'
  script=$(realpath -- "$script") || die 'Не удалось определить путь установщика.'
  while :; do
    printf '\nПанель %s уже установлена. Выберите обслуживание:\n' "$kind"
    printf '%s\n' '  1. Диагностика' '  2. Ресурсы VPS' '  3. Создать резервную копию' \
      '  4. Проверить копию' '  5. Подготовить восстановление отдельно'
    if [[ $kind == gowave ]]; then
      printf '%s\n' '  6. Проверить защиту GoWave' '  7. Инструкция по обновлению и восстановлению доступа'
    else
      printf '%s\n' '  6. Проверка TLS' '  7. Предпросмотр ремонта' '  8. Проверить копию перед переносом в GoWave'
    fi
    printf '%s\n' '  9. Список резервных копий' ' 10. Снимок конфигурации и TLS' \
      ' 11. Проверить снимок конфигурации' ' 12. Сетевые параметры VPS' ' 13. Перезапустить панель'
    printf '%s\n' '  0. Выход (установка не выполняется)'
    read -r -p 'Выберите [0]: ' choice || return 0
    option='' target=''
    case "$choice" in
      ''|0) return 0 ;;
      1) option=--status ;;
      2) option=--resources ;;
      3) option=--backup ;;
      4) option=--verify-backup ;;
      5) option=--prepare-restore ;;
      6) if [[ $kind == gowave ]]; then option=--audit-gowave; else option=--tls-3xui; fi ;;
      7)
        if [[ $kind == gowave ]]; then
          printf '%s\n' 'Сначала создайте и проверьте копию (пункты 3 и 4), затем используйте штатное обновление в панели GoWave.' \
            'Для восстановления доступа штатный CLI: gowave cli. Смена доменов требует согласованной перенастройки TLS, ноды и подписок.' \
            'Мастер не запускает обновление, не удаляет базу и не меняет домены.'
          continue
        fi
        option=--repair-plan-3xui ;;
      8) if [[ $kind == 3xui ]]; then option=--migration-check-3xui; else continue; fi ;;
      9) option=--backup-list ;;
      10) option=--snapshot-config ;;
      11) option=--verify-config-snapshot ;;
      12) option=--network-report ;;
      13) option=--restart-panel ;;
      *) printf 'Выберите номер из меню.\n'; continue ;;
    esac
    if [[ $kind == 3xui && $option =~ ^--(status|backup|verify-backup|prepare-restore)$ ]]; then
      option="$option-3xui"
    fi
    if [[ $option == --verify-backup* || $option == --prepare-restore* || $option == --migration-check-3xui || $option == --verify-config-snapshot ]]; then
      read -r -p 'Путь к копии (пусто — отменить): ' target || return 0
      [[ -n $target ]] || continue
      bash "$script" "$option" "$target" || printf 'Проверка или операция завершилась ошибкой; см. вывод выше.\n' >&2
    else
      bash "$script" "$option" || printf 'Проверка или операция завершилась ошибкой; см. вывод выше.\n' >&2
    fi
  done
}

case "${1:-}" in
  -h|--help) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; usage; exit 0 ;;
  --list-routing-profiles) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; list_routing_profiles; exit 0 ;;
  --check-happ-profile)
    [[ $# -eq 2 ]] || die 'Укажите файл экспорта Happ.'
    command -v timeout >/dev/null && command -v python3 >/dev/null || die 'Нужны timeout и python3.'
    timeout 5 python3 - check "$2" < <(emit_happ_helper) || die 'Профиль Happ не прошёл проверку.'
    exit 0 ;;
  --list-happ-profiles) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; happ_catalog_list; exit 0 ;;
  --manage)
    [[ $# -eq 1 ]] || die 'Лишние аргументы.'
    (( EUID == 0 )) || die 'Запустите --manage с sudo.'
    manage_existing_panel "$(managed_panel_kind)"
    exit 0 ;;
  --backup-list)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die 'Используйте --backup-list [--json].'
    (( EUID == 0 )) || die 'Запустите --backup-list с sudo.'
    if [[ $# -eq 2 ]]; then backup_catalog json; else backup_catalog text; fi
    exit 0 ;;
  --snapshot-config|--verify-config-snapshot)
    (( EUID == 0 )) || die "Запустите $1 с sudo."
    for cmd in python3 timeout openssl; do command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."; done
    if [[ $1 == --snapshot-config ]]; then
      [[ $# -eq 1 ]] || die 'Лишние аргументы.'
      kind=$(managed_panel_kind)
      [[ $kind == gowave || $kind == 3xui ]] || die 'Не распознана единственная управляемая панель.'
      command -v flock >/dev/null || die 'Не найдена команда flock.'
      lock_installer
      config_snapshot_tool create "$kind"
    else
      [[ $# -eq 2 ]] || die 'Укажите каталог снимка.'
      config_snapshot_tool verify "$2"
    fi
    exit 0 ;;
  --network-report)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die 'Используйте --network-report [--json].'
    if [[ $# -eq 2 ]]; then network_report json; else network_report text; fi
    exit 0 ;;
  --restart-panel)
    [[ $# -eq 1 ]] || die 'Лишние аргументы.'
    (( EUID == 0 )) || die 'Запустите --restart-panel с sudo.'
    for cmd in systemctl flock stat install; do command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."; done
    restart_managed_panel "$(managed_panel_kind)"
    exit 0 ;;
  --audit-gowave)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die 'Используйте --audit-gowave [--json].'
    if [[ $# -eq 2 ]]; then audit_gowave json; else audit_gowave text; fi
    exit 0 ;;
  --migration-check-3xui)
    [[ $# -eq 2 || ( $# -eq 3 && $3 == --json ) ]] || die 'Используйте --migration-check-3xui DIR [--json].'
    (( EUID == 0 )) || die 'Запустите --migration-check-3xui с sudo.'
    if [[ $# -eq 3 ]]; then migration_check_3xui "$2" json; else migration_check_3xui "$2" text; fi
    exit 0 ;;
  --resources)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die 'Используйте --resources [--json].'
    command -v timeout >/dev/null || die 'Не найдена команда timeout.'
    if [[ $# -eq 2 ]]; then resource_report json; else resource_report text; fi
    exit 0 ;;
  --check) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; mode=check ;;
  --check-ip)
    [[ $# -ge 2 && $# -le 3 ]] || die 'Укажите VPS_IP [VPS_IP_2].'
    shift
    check_chebur_ip "$@"
    exit $? ;;
  --check-dns)
    [[ $# -ge 4 && $# -le 5 ]] || die 'Укажите PANEL SUB VPS_IP [VPS_IP_2].'
    command -v timeout >/dev/null && command -v python3 >/dev/null || die 'Нужны timeout и python3.'
    shift
    check_dns_plan "$@" || die 'Проверка DNS не пройдена.'
    exit 0 ;;
  --install-xray-editor)
    [[ $# -eq 1 ]] || die 'Лишние аргументы.'
    (( EUID == 0 )) || die 'Запустите --install-xray-editor с sudo.'
    for cmd in curl stat install ln mktemp sha256sum flock; do
      command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
    done
    lock_installer
    tmp=$(umask 077; mktemp -d -- /tmp/gowave-editor.XXXXXXXX)
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    install_xray_editor || die 'Редактор не установлен. Настройки панели не менялись.'
    print_editor_hint
    exit 0 ;;
  --backup-3xui|--verify-backup-3xui|--prepare-restore-3xui)
    module_action=--backup
    if [[ $1 == --backup-3xui ]]; then
      [[ $# -eq 1 ]] || die 'Используйте --backup-3xui без аргументов.'
      [[ -f /etc/x-ui/x-ui.db && ! -L /etc/x-ui/x-ui.db ]] || die 'Не найдена стандартная установка 3x-ui.'
    else
      [[ $# -eq 2 ]] || die "Укажите папку: $1 DIR."
      module_action=--verify-backup
      [[ $1 != --prepare-restore-3xui ]] || module_action=--prepare-restore
    fi
    (( EUID == 0 )) || die "Запустите $1 с sudo."
    for cmd in curl mktemp sha256sum python3; do
      command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
    done
    if [[ $module_action == --backup || $module_action == --prepare-restore ]]; then
      command -v flock >/dev/null || die 'Не найдена команда flock.'
      lock_installer
    fi
    shift
    tmp=$(umask 077; mktemp -d -- /tmp/gowave-3xui-backup.XXXXXXXX)
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    run_packaged_3xui "$module_action" "$@"
    exit 0 ;;
  --tls-3xui)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die 'Используйте --tls-3xui [--json].'
    (( EUID == 0 )) || die 'Запустите --tls-3xui с sudo.'
    for cmd in python3 timeout; do
      command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
    done
    if [[ $# -eq 2 ]]; then xui_tls_report json; else xui_tls_report text; fi
    exit 0 ;;
  --status-3xui|--repair-plan-3xui)
    [[ $# -eq 1 || ( $# -eq 2 && $2 == --json ) ]] || die "Используйте $1 [--json]."
    module_action=--status
    [[ $1 != --repair-plan-3xui ]] || module_action=--repair-plan
    (( EUID == 0 )) || die "Запустите $1 с sudo."
    [[ -f /etc/x-ui/x-ui.db && ! -L /etc/x-ui/x-ui.db ]] || die 'Не найдена стандартная установка 3x-ui.'
    for cmd in curl mktemp sha256sum; do
      command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
    done
    shift
    tmp=$(umask 077; mktemp -d -- /tmp/gowave-3xui-status.XXXXXXXX)
    trap on_exit EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    run_packaged_3xui "$module_action" "$@"
    exit 0 ;;
  --status)
    if [[ $# -eq 1 ]]; then status_report text
    elif [[ $# -eq 2 && $2 == --json ]]; then status_report json
    else die 'Используйте --status [--json].'
    fi
    exit 0 ;;
  --backup)
    [[ $# -eq 1 ]] || die 'Лишние аргументы.'
    (( EUID == 0 )) || die 'Запустите --backup с sudo.'
    command -v flock >/dev/null && command -v timeout >/dev/null || die 'Нужны flock и timeout.'
    lock_installer
    backup_tool create || die 'Архив не создан или проверка копии не пройдена.'
    exit 0 ;;
  --verify-backup)
    [[ $# -eq 2 ]] || die 'Укажите файл архива.'
    command -v timeout >/dev/null || die 'Не найдена команда timeout.'
    backup_tool verify "$2" || die 'Архив не прошёл проверку.'
    exit 0 ;;
  --prepare-restore)
    [[ $# -eq 2 ]] || die 'Укажите файл архива.'
    (( EUID == 0 )) || die 'Запустите --prepare-restore с sudo.'
    command -v flock >/dev/null && command -v timeout >/dev/null || die 'Нужны flock и timeout.'
    lock_installer
    backup_tool prepare "$2" || die 'Файлы восстановления не подготовлены.'
    exit 0 ;;
  --test-renewal)
    [[ $# -eq 1 ]] || die 'Лишние аргументы.'
    (( EUID == 0 )) || die 'Запустите проверку сертификата с sudo.'
    command -v certbot >/dev/null && command -v flock >/dev/null || die 'Нужны Certbot и flock.'
    lock_installer
    lineage=$(runtime_domain PANEL_DOMAIN) || die 'Конфигурация GoWave не найдена.' 
    [[ $lineage =~ ^[A-Za-z0-9][A-Za-z0-9.-]*\.[A-Za-z0-9-]+$ &&
       -f /etc/letsencrypt/renewal/$lineage.conf ]] || die 'Стандартный сертификат GoWave не найден.'
    certbot renew --dry-run --cert-name "$lineage" --non-interactive ||
      die "Пробное продление $lineage не прошло."
    exit 0 ;;
  --check-replace) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; mode=check_replace ;;
  --replace-panels) [[ $# -eq 1 ]] || die 'Лишние аргументы.'; mode=replace ;;
  '') [[ $# -eq 0 ]] || die 'Лишние аргументы.'; mode=install ;;
  *) die 'Неизвестный аргумент. См. --help.' ;;
esac

[[ "$(uname -s)" == Linux ]] || die 'Запустите на Linux VPS, не на Windows.'
if [[ $mode == install || $mode == replace || $mode == check_replace ]]; then
  (( EUID == 0 )) || die 'Запустите: sudo bash gowave-pro.sh'
  [[ $mode == check_replace || ( -t 0 && -t 1 ) ]] || die 'Запустите в интерактивном SSH-терминале, без перенаправления вывода.'
fi

[[ -r /etc/os-release ]] || die 'Не удалось определить дистрибутив.'
. /etc/os-release
supports_install_os "${ID:-}" "${VERSION_ID:-}" ||
  die 'Этот сценарий рассчитан на Debian 12, Ubuntu 24.04 и Ubuntu 26.04.'
for cmd in curl ss systemctl mktemp sha256sum python3; do
  command -v "$cmd" >/dev/null || die "Не найдена команда $cmd."
done
rollback_enabled=no
backup=''
tmp=''
unset GW_PRO_PANEL GW_PRO_SUB
selected_panel=gowave
GW_PRO_PANEL_CHANNEL=stable
if [[ $mode == install ]]; then
  existing_kind=$(managed_panel_kind)
  case "$existing_kind" in
    gowave|3xui) manage_existing_panel "$existing_kind"; exit 0 ;;
    multiple) die 'Найдены обе управляемые панели. Используйте отдельные команды диагностики.' ;;
  esac
fi
if [[ $mode == install ]] && ! choose_panel; then
  printf 'Отменено.\n'
  exit 0
fi
if [[ $mode == install || $mode == replace ]]; then
  command -v flock >/dev/null && command -v timeout >/dev/null || die 'Нужны flock и timeout.'
  lock_installer
fi
state=$(systemctl is-system-running 2>/dev/null || true)
case "$state" in
  running|degraded) ;;
  *) die 'systemd не готов. Запустите на отдельном Linux VPS с systemd.' ;;
esac
managed_xui_replacement_https() {
  timeout 45 python3 - <<'GW_XUI_REPLACEMENT_CHECK'
# The normalised fingerprints correspond to the exact installer-generated
# 1.1.5 templates. No credentials or host-specific values are printed.
import hashlib, os, re, stat, subprocess, sys
from pathlib import Path

def safe_read(path, uid=0):
    p=Path(path)
    if p.resolve(strict=True)!=p: raise ValueError('symlink')
    with os.fdopen(os.open(p,os.O_NOFOLLOW|os.O_NONBLOCK|os.O_RDONLY),'rb') as f:
        s=os.fstat(f.fileno())
        if s.st_uid!=uid or not stat.S_ISREG(s.st_mode) or s.st_mode&0o022 or not 1<=s.st_size<=131072: raise ValueError('unsafe file')
        return f.read(131073).decode('utf-8')

def one(pat,text):
    m=re.findall(pat,text,re.M)
    if len(m)!=1: raise ValueError('unexpected shape')
    return m[0]

def digest(text): return hashlib.sha256(text.encode()).hexdigest()

def verify(http,stream,renew,timer):
    names=list(dict.fromkeys(re.findall(r'^    server_name ([a-z0-9.-]+);$',http,re.M)))
    if len(names)!=(2 if stream is not None else 1): raise ValueError('names')
    if not all(len(n)<=253 and len(n.split('.'))>=2 and all(re.fullmatch(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?',l) for l in n.split('.')) for n in names): raise ValueError('domain')
    panel=one(r'^    location \^~ (/[a-f0-9]{32}/) \{\n        proxy_pass http://127\.0\.0\.1:17890;$',http)
    pairs=[(names[0],'panel.example.net'),(panel,'/11111111111111111111111111111111/')]
    if stream is not None:
        ws=one(r'^    location = (/[a-zA-Z0-9_-]{6,80}/?) \{\n        proxy_pass http://127\.0\.0\.1:18501;$',http)
        x=one(r'^    location \^~ (/[a-zA-Z0-9_-]{6,80}/) \{\n        proxy_pass http://127\.0\.0\.1:18502;$',http)
        grpc=one(r'^    location \^~ (/[a-zA-Z0-9_-]{6,80}/) \{\n        grpc_pass grpc://127\.0\.0\.1:18503;$',http)
        pairs += [(names[1],'vpn.example.net'),(ws,'/fixtureWS/'),(x,'/fixtureX/'),(grpc,'/fixtureGRPC/')]
    if len(set(p for p,_ in pairs))!=len(pairs): raise ValueError('overlap')
    # One-pass literal substitution avoids overlapping names and replacement collisions.
    pattern=re.compile('|'.join(re.escape(p) for p,_ in sorted(pairs,key=lambda a:-len(a[0]))))
    normalize=lambda t:pattern.sub(lambda m:dict(pairs)[m.group()],t)
    h=digest(normalize(http))
    if stream is None:
        if h!='08b33ccdb60ae422c882a2cde461ec541c3c2b0224c98618dd4a7cc5e2c7e13f': raise ValueError('unknown https')
    elif h not in {'b06a6bfa2f190bf082d0a05f5f0c0812e85491fe7a5c5581a7c00c4acbe7e547','709c0dd282615238d42693c495510aebf8708ced0f8e4b3e27b7ac07234dc831'} or digest(normalize(stream))!='dacd97927d6cc37583e97a1418b14421cae51560a5e7be35c18c9d7b1e4fece0': raise ValueError('unknown gateway')
    if digest(normalize(renew))!='aba65babd891cf45539e7b36cb0e9a22c655002ee835cd257068e6b35accb9eb' or digest(timer)!='2cf366703af9091296b4d0dc9465a183b41ad4085cff94e5bd675e97dd0f99d2': raise ValueError('unknown renewal')

def check_main(main,has_stream,conffiles):
    include='\ninclude /etc/nginx/gowave-xui-stream.conf;\n'
    if has_stream:
        if not main.endswith(include) or main.count('include /etc/nginx/gowave-xui-stream.conf;')!=1: raise ValueError('unknown main include')
        main=main[:-len(include)]
    matches=re.findall(r'^\s*/etc/nginx/nginx\.conf\s+([0-9a-f]{32})(?:\s|$)',conffiles,re.M)
    if len(matches)!=1 or hashlib.md5(main.encode(),usedforsecurity=False).hexdigest()!=matches[0]: raise ValueError('modified nginx.conf')

def main():
    nginx=Path('/etc/nginx'); sy=nginx/'gowave-xui-stream.conf'
    http=safe_read(nginx/'conf.d/gowave-xui-https.conf')
    stream=safe_read(sy) if sy.exists() or sy.is_symlink() else None
    verify(http,stream,safe_read('/etc/systemd/system/gowave-xui-certbot.service'),safe_read('/etc/systemd/system/gowave-xui-certbot.timer'))
    conf=subprocess.check_output(['dpkg-query','-W','-f=${Conffiles}','nginx-common'],text=True,timeout=10)
    check_main(safe_read(nginx/'nginx.conf'),stream is not None,conf)
    default=nginx/'sites-enabled/default'
    if default.exists() or default.is_symlink():
        target=nginx/'sites-available/default'
        if not default.is_symlink() or default.resolve(strict=True)!=target: raise ValueError('custom default site')
        hashes=re.findall(r'^\s*/etc/nginx/sites-available/default\s+([0-9a-f]{32})(?:\s|$)',conf,re.M)
        if len(hashes)!=1 or hashlib.md5(safe_read(target).encode(),usedforsecurity=False).hexdigest()!=hashes[0]: raise ValueError('modified default site')
    service=safe_read('/etc/systemd/system/x-ui.service')
    if one(r'^ExecStart=(.+)$',service)!='/usr/local/x-ui/x-ui' or one(r'^ExecStartPre=(.+)$',service)!='/usr/local/x-ui/gowave-local-guard --guard-local': raise ValueError('unknown panel service')
    for unit in ('x-ui.service','gowave-xui-certbot.service','gowave-xui-certbot.timer'):
        drop=subprocess.check_output(['systemctl','show',unit,'--property=DropInPaths','--value'],text=True,timeout=5).strip()
        fragment=subprocess.check_output(['systemctl','show',unit,'--property=FragmentPath','--value'],text=True,timeout=5).strip()
        if drop or fragment!='/etc/systemd/system/'+unit: raise ValueError('custom unit')
    for path in ('/var/lib/gowave-xui-https','/var/www/gowave-xui-acme'):
        p=Path(path); st=p.lstat()
        if p.resolve(strict=True)!=p or not stat.S_ISDIR(st.st_mode) or st.st_uid!=0 or st.st_mode&0o022: raise ValueError('unsafe managed directory')
    print('https-gateway' if stream is not None else 'https')

if __name__=='__main__':
    try: main()
    except (OSError,ValueError,UnicodeError,subprocess.SubprocessError):
        print('Не совпала управляемая конфигурация 3x-ui/HTTPS; замена отменена.',file=sys.stderr)
        sys.exit(1)
GW_XUI_REPLACEMENT_CHECK
}

# Fresh deployment on a dedicated VPN host. Never purge Docker or system packages.
replacement_plan() {
  local p u f id dir image svc ngsite xui_https_mode=''
  paths=() units=() containers=() found=0
  # Only recognise our exact HTTPS template; marker comments alone do not
  # prove a vhost or renewal job belongs to the installer.
  if [[ -e /etc/nginx/conf.d/gowave-xui-https.conf || -L /etc/nginx/conf.d/gowave-xui-https.conf ||
        -e /etc/nginx/gowave-xui-stream.conf || -L /etc/nginx/gowave-xui-stream.conf ]]; then
    [[ $(managed_panel_kind) == 3xui ]] || die 'Не распознана единственная управляемая 3x-ui.'
    xui_https_mode=$(managed_xui_replacement_https) || die 'HTTPS-конфигурация 3x-ui не распознана.'
    [[ $xui_https_mode == https || $xui_https_mode == https-gateway ]] || die 'Неизвестный режим 3x-ui.'
    units+=(gowave-xui-certbot.timer gowave-xui-certbot.service)
    paths+=(/var/lib/gowave-xui-https /var/www/gowave-xui-acme)
  fi
  for p in /etc/x-ui /usr/local/x-ui /opt/gowave /opt/gowave-docker \
           /opt/gowave-node /opt/gowave-extended /opt/gowave-subpage \
           /opt/remnawave /opt/remnanode /opt/remnawave-subscription-page; do
    if [[ -e "$p" || -L "$p" ]]; then
      [[ -d "$p" && ! -L "$p" ]] || die "Нестандартный путь $p. Замена остановлена."
      if [[ -n $xui_https_mode && $p != /etc/x-ui && $p != /usr/local/x-ui ]]; then
        die "Найдена другая панель: $p. Замена отменена."
      fi
      paths+=("$p"); found=1
    fi
  done
  for u in gowave-update.path x-ui gowave gowave-node remnanode; do
    if systemctl cat "$u" >/dev/null 2>&1; then
      if [[ -n $xui_https_mode && $u != x-ui ]]; then die "Найдена другая служба: $u."; fi
      units+=("$u"); found=1
    fi
  done
  if command -v docker >/dev/null && systemctl is-active --quiet docker; then
    local ids
    ids=$(docker ps -a -q --no-trunc) || die 'Не удалось прочитать список Docker.'
    while IFS= read -r id; do
      [[ -n $id ]] || continue
      dir=$(docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$id") ||
        die 'Не удалось проверить контейнер.'
      image=$(docker inspect -f '{{.Config.Image}}' "$id") ||
        die 'Не удалось определить образ контейнера.'
      case "$dir" in
        /opt/gowave-docker|/opt/gowave-node|/opt/gowave-subpage|\
        /opt/remnawave|/opt/remnawave/nginx|/opt/remnanode|/opt/remnawave-subscription-page)
          case "$image" in
            *gowave*|remnawave/*|ghcr.io/remnawave/*|nginx:*|postgres:*|redis:*|valkey/valkey:*)
              containers+=("$id"); found=1 ;;
            *) die "В проекте $dir найден неопознанный образ: $image." ;;
          esac ;;
      esac
    done <<<"$ids"
  elif [[ -d /opt/gowave-docker || -d /opt/remnawave || -d /opt/gowave-subpage ]]; then
    die 'Обнаружена панель Docker, но демон недоступен. Старую установку не трогаю.'
  fi
  (( found )) || die 'Поддерживаемая старая панель не обнаружена. Используйте обычную установку на чистом VPS.'
  for p in /opt/pasarguard /etc/apache2 /etc/caddy; do
    [[ ! -e "$p" && ! -L "$p" ]] || die "Найден неподдерживаемый сервис $p. Ничего не изменено."
  done

  xui_renew_paths=()
  [[ -z $xui_https_mode ]] || xui_renew_paths=(/etc/systemd/system/gowave-xui-certbot.timer /etc/systemd/system/gowave-xui-certbot.service)
  nginx_paths=()
  if [[ -d /etc/nginx ]]; then
    [[ -f /etc/nginx/nginx.conf && ! -L /etc/nginx/nginx.conf ]] ||
      die 'Нестандартный основной конфиг Nginx.'
    command -v nginx >/dev/null || die 'Конфигурация Nginx есть, бинарник недоступен.'
    nginx -t >/dev/null 2>&1 || die 'Текущая конфигурация Nginx не проходит nginx -t.'
    for f in /etc/nginx/conf.d/*.conf /etc/nginx/sites-enabled/* /etc/nginx/stream-enabled/* /etc/nginx/gowave-stream.conf /etc/nginx/gowave-xui-stream.conf; do
      [[ -e "$f" || -L "$f" ]] || continue
      [[ -f "$f" ]] || die "Нестандартная конфигурация Nginx: $f."
      ngsite=false
      if [[ -n $xui_https_mode && $f != /etc/nginx/conf.d/gowave-xui-https.conf &&
            $f != /etc/nginx/gowave-xui-stream.conf && $f != /etc/nginx/sites-enabled/default ]]; then
        die "Найден другой активный конфиг Nginx: $f. Замена отменена."
      fi
      if [[ -n $xui_https_mode && $f == /etc/nginx/conf.d/gowave-xui-https.conf ]]; then
        ngsite=true
      elif [[ $xui_https_mode == https-gateway && $f == /etc/nginx/gowave-xui-stream.conf ]]; then
        ngsite=true
      elif [[ $f == /etc/nginx/conf.d/gowave.conf ]] &&
         grep -Eq 'gowave-(acme|cover)|Managed by Gowave' "$f"; then
        ngsite=true
      elif [[ $f == /etc/nginx/gowave-stream.conf ]] &&
           grep -qxF '# Managed by Gowave install-extended.sh' "$f"; then
        ngsite=true
      elif [[ $f == /etc/nginx/sites-enabled/default && \
              -L "$f" && "$(readlink -f "$f")" == /etc/nginx/sites-available/default ]] &&
           grep -q 'root /var/www/html;' "$f" &&
           ! grep -Eq '^[[:space:]]*(proxy_pass|fastcgi_pass|grpc_pass|include|ssl_certificate|access_log)[[:space:]]|^[[:space:]]*server_name[[:space:]]+[^_[:space:]]' "$f"; then
        # The distro default is left in place; it occupies TCP 80 only.
        if grep -Eq '^[[:space:]]*listen[[:space:]].*443' "$f"; then
          die "В стандартном сайте Nginx настроен HTTPS: $f."
        fi
        continue
      elif [[ -d /etc/x-ui && -f /etc/nginx/stream-enabled/stream.conf ]] &&
           grep -q 'upstream xray { server 127.0.0.1:8443; }' /etc/nginx/stream-enabled/stream.conf; then
        case "$f" in
          /etc/nginx/stream-enabled/stream.conf)
            grep -qF 'proxy_pass $sni_name;' "$f" && ngsite=true ;;
          /etc/nginx/sites-enabled/00-maps.conf)
            grep -qF '$serve_clash_yaml' "$f" && ngsite=true ;;
          /etc/nginx/sites-enabled/80.conf)
            grep -qF 'return 301 https://$host$request_uri;' "$f" && ngsite=true ;;
          /etc/nginx/sites-enabled/*)
            grep -qF 'include /etc/nginx/snippets/includes.conf;' "$f" &&
              grep -Eq '^[[:space:]]*listen[[:space:]]+(7443|9443)[[:space:]]+ssl' "$f" && ngsite=true ;;
        esac
      fi
      [[ $ngsite == true ]] || die "Найден непознанный активный конфиг Nginx: $f. Сайты не трогаю."
      nginx_paths+=("$f")
    done
    # Reject custom stream/listeners in the top-level file.
    if grep -E '^[[:space:]]*(listen|server|stream)[[:space:]]' /etc/nginx/nginx.conf |
       grep -vxF 'stream { include /etc/nginx/stream-enabled/*.conf; }' |
       grep -q .; then
      die 'В nginx.conf есть нестандартная конфигурация. Ничего не изменено.'
    fi
  fi
  printf 'Для новой установки распознано: %d каталогов, %d служб, %d Docker-контейнеров, %d конфигов Nginx.\n' \
    "${#paths[@]}" "${#units[@]}" "${#containers[@]}" "${#nginx_paths[@]}"
  (("${#paths[@]}")) && printf '  %s\n' "${paths[@]}"
  (("${#units[@]}")) && printf '  Служба: %s\n' "${units[@]}"
  (("${#nginx_paths[@]}")) && printf '  Конфиг: %s\n' "${nginx_paths[@]}"
  return 0
}

archive_path() {
  local p=$1
  [[ -e "$p" || -L "$p" ]] || return 0
  install -d -m 0700 -- "$backup$(dirname -- "$p")"
  printf '%s\n' "$p" >>"$backup/moved-paths.txt"
  mv -T -- "$p" "$backup$p"
}

prepare_replacement() {
  local p u id state active
  backup=$(mktemp -d -- /root/gowave-replaced.XXXXXXXX)
  chmod 0700 "$backup"
  printf 'Резервная папка: %s\n' "$backup"
  export GOWAVE_PRO_REPLACE_ID
  GOWAVE_PRO_REPLACE_ID=$(printf '%s' "${backup##*.}" | tr '[:upper:]' '[:lower:]')
  printf '%s\n' "${paths[@]}" >"$backup/panel-paths.txt"
  printf '%s\n' "${units[@]}" >"$backup/units.txt"
  printf '%s\n' "${containers[@]}" >"$backup/containers.txt"
  if [[ -d /etc/nginx ]]; then
    cp -a -- /etc/nginx "$backup/nginx-original" ||
      die 'Не удалось сохранить конфигурацию Nginx, установка не начата.'
  fi
  printf '%s\n' preflight >"$backup/phase"
  for u in "${units[@]}"; do
    state=$(systemctl is-enabled "$u" 2>/dev/null || true)
    active=$(systemctl is-active "$u" 2>/dev/null || true)
    printf '%s\t%s\t%s\n' "$u" "${state:-unknown}" "${active:-unknown}" >>"$backup/unit-state.tsv"
  done
  if systemctl is-active --quiet nginx; then : >"$backup/nginx-was-active"; fi
  if (("${#containers[@]}")); then
    docker inspect "${containers[@]}" >"$backup/docker-inspect.json" ||
      die 'Не удалось сохранить метаданные контейнеров, установка не начата.'
    docker inspect -f '{{.Id}} {{if .HostConfig.RestartPolicy.Name}}{{.HostConfig.RestartPolicy.Name}}{{else}}no{{end}} {{.HostConfig.RestartPolicy.MaximumRetryCount}} {{.State.Running}}' "${containers[@]}" |
      awk 'BEGIN{OFS="\t"} NF==4 {print $1,$2,$3,$4}' >"$backup/docker-state.tsv"
    [[ $(wc -l <"$backup/docker-state.tsv") -eq ${#containers[@]} ]] ||
      die 'Не удалось сохранить состояния Docker, замена не начата.'
  fi
  rollback_enabled=yes
  printf '%s\n' taking-offline >"$backup/phase"
  if (("${#containers[@]}")); then
    # Existing containers, images, databases and volumes stay on disk.
    docker update --restart=no "${containers[@]}" >/dev/null || die "Не удалось отключить автозапуск контейнеров. Копии: $backup"
    docker stop "${containers[@]}" >/dev/null || die "Не удалось остановить контейнеры. Копии: $backup"
  fi
  for u in "${units[@]}"; do
    state=$(systemctl is-enabled "$u" 2>/dev/null || true)
    systemctl stop "$u" || die "Не удалось остановить $u. Копии: $backup"
    if [[ $state == enabled || $state == enabled-runtime ]]; then
      systemctl disable "$u" >/dev/null || die "Не удалось отключить $u. Копии: $backup"
    fi
  done
  if systemctl is-active --quiet nginx; then
    systemctl stop nginx || die "Не удалось остановить Nginx. Копии: $backup"
  fi
  local extra_paths=()
  if (( ${#xui_renew_paths[@]} )); then
    extra_paths=(/etc/systemd/system/x-ui.service "${xui_renew_paths[@]}")
  else
    extra_paths=(/etc/systemd/system/gowave.service /etc/systemd/system/gowave.service.d \
      /etc/systemd/system/gowave-node.service /etc/systemd/system/gowave-node.service.d \
      /etc/systemd/system/gowave-update.path /etc/systemd/system/gowave-update.service \
      /etc/systemd/system/remnanode.service /etc/systemd/system/x-ui.service \
      /usr/local/bin/gowave /var/lib/gowave-node /var/lib/remnanode \
      /var/www/gowave-cover /var/www/gowave-acme)
  fi
  for p in "${paths[@]}" "${nginx_paths[@]}" "${extra_paths[@]}"; do
    archive_path "$p"
  done
  if [[ -f /etc/nginx/nginx.conf ]]; then
    : >"$backup/nginx-main-changed"
    sed -i \
      -e '\#^include /etc/nginx/gowave-stream\.conf;$#d' \
      -e '\#^include /etc/nginx/gowave-xui-stream\.conf;$#d' \
      -e '\#^stream { include /etc/nginx/stream-enabled/\*\.conf; }$#d' \
      -e 's#^load_module /usr/lib/nginx/modules/ngx_stream_module.so; ##' \
      /etc/nginx/nginx.conf
  fi
  if [[ -f /etc/nginx/nginx.conf ]]; then nginx -t || die "Nginx: проверьте резервную копию $backup"; fi
  systemctl daemon-reload || die "Не удалось перечитать службы. Копии: $backup"
  printf 'Предыдущие файлы сохранены: %s. Старые Docker-тома не удалены.\n' "$backup"
}

check_ports() {
busy=$(ss -Hltn 'sport = :80 or sport = :443 or sport = :18501 or sport = :18502 or sport = :18503') ||
  die 'Не удалось проверить TCP-порты.'
if [[ -n $busy ]]; then
  printf '%s\n' "$busy" >&2
  die 'Один из нужных портов уже занят (80, 443, 18501–18503).'
fi

}
if [[ $mode == replace || $mode == check_replace ]]; then
  unset DOCKER_CONTEXT
  export DOCKER_HOST=unix:///var/run/docker.sock
  replacement_plan
  if [[ $mode == check_replace ]]; then
    printf 'Предпросмотр: службы, файлы и контейнеры не изменены.\n'
    exit 0
  fi
else
for path in /opt/gowave /opt/gowave-docker /opt/gowave-node \
            /opt/gowave-subpage /opt/gowave-extended \
            /opt/remnawave /opt/remnanode /opt/pasarguard /etc/x-ui /usr/local/x-ui \
            /etc/systemd/system/x-ui.service /etc/systemd/system/gowave.service \
            /etc/systemd/system/gowave-node.service \
            /etc/nginx /etc/caddy /etc/apache2 /etc/letsencrypt; do
  if [[ -e "$path" || -L "$path" ]]; then
    die "Найден $path. Этот установщик не заменяет существующую панель или веб-сервер."
  fi
done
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


fi

if [[ $selected_panel == 3xui ]]; then
  tmp=$(umask 077; mktemp -d -- /tmp/gowave-3xui.XXXXXXXX)
  trap on_exit EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  run_packaged_3xui
  exit 0
fi

if [[ $GW_PRO_PANEL_CHANNEL == dev ]]; then
  printf '%s\n' 'Выбрана экспериментальная сборка GoWave dev-644e7af. Только новая тестовая установка.' \
    'Возможны изменения схемы базы; переход обратно на stable без проверки и копии небезопасен.'
fi

cat <<'PROMPT'
Понадобятся два DNS-имени: одно для панели и ноды, второе для подписок.
Можно указать свои имена без CDN или сгенерировать бесплатные имена по IPv4.
Мастер проверяет DNS до установки и до остановки старой панели.
После установки и проверок мастер покажет адреса и новые данные для входа.
PROMPT
select_install_domains
offer_chebur_ip_check
if [[ $mode == replace ]]; then
  printf '%s\n' 'Старые VPN-службы остановятся; новая панель не импортирует пользователей или ключи.' \
    'Операция только для выделенного VPN-сервера. Перед продолжением сделайте снимок VPS у провайдера.'
  read -r -p 'Для подтверждения напишите REPLACE VPN PANELS: ' answer || die 'Нет подтверждения.'
  [[ $answer == 'REPLACE VPN PANELS' ]] || { printf 'Отменено.\n'; exit 0; }
else
  read -r -p 'Начать установку на этом чистом VPS? Введите yes: ' answer || die 'Нет подтверждения.'
  [[ $answer == yes ]] || { printf 'Отменено.\n'; exit 0; }
fi

[[ -d /root && ! -L /root && $(stat -c '%u:%a' -- /root) =~ ^0:(700|750|755)$ ]] || die 'Небезопасный каталог /root для временных файлов установки.'
# Avoid RAM-backed /tmp for the large GoWave release assets.
tmp=$(umask 077; mktemp -d -- /root/gowave-pro.XXXXXXXX)
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
(umask 077; emit_happ_helper >"$tmp/gw-happ-routing.py")
select_install_profiles
select_mihomo_template
mihomo_selected=no
[[ -z $GW_PRO_MIHOMO_NAME ]] || mihomo_selected=yes
phase_print 'Загружаю и сверяю закреплённые файлы GoWave.' 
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
python3 - "$tmp/install-extended.sh" "$mode" "$GW_PRO_ROUTE_MODE" "$GW_PRO_DOMAIN_PRESET" "$mihomo_selected" <<'GW_PY'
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

def patch_cover_site():
    # Replace the template generator, not its attribution. No third-party
    # cover content or generator is used by this wrapper.
    head = "extended_stage_site() (\n"
    end = "\nextended_wait_https() {"
    if src.count(head) != 1 or src.count(end) != 1:
        raise SystemExit("Unexpected upstream cover site layout")
    start = src.index(head)
    stop = src.index(end, start)
    replace(src[start:stop], r'''extended_stage_site() (
    local stage marker=gowave-pro-cover-v1
    if [[ -e "$COVER_ROOT" || -L "$COVER_ROOT" ]]; then
        if [[ ! -L "$COVER_ROOT" && -f "$COVER_ROOT/index.html" && ! -L "$COVER_ROOT/index.html" &&
              -f "$COVER_ROOT/.gowave-cover" && ! -L "$COVER_ROOT/.gowave-cover" &&
              $(cat "$COVER_ROOT/.gowave-cover") == "$marker" ]]; then
            if have restorecon; then run restorecon -R "$COVER_ROOT"; fi
            return 0
        fi
        die "$(t "Каталог $COVER_ROOT уже занят." "The directory $COVER_ROOT is already in use.")"
    fi
    info "$(t 'GoWave Pro · готовлю сайт проекта' 'GoWave Pro · preparing the project website')"
    (umask 022; mkdir -p -- "$(dirname -- "$COVER_ROOT")") || die 'Не удалось создать каталог сайта.'
    stage=$(mktemp -d -- "$COVER_ROOT.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    cat >"$stage/index.html" <<'GW_PRO_COVER'
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>GoWave Pro</title>
<style>
:root{color-scheme:dark;--bg:#0b1417;--panel:#111f23;--mint:#9ae6bd;--muted:#aac2bd}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:grid;place-items:center;padding:1.5rem;background:radial-gradient(ellipse at 60% 0,#1b3736,transparent 58%),var(--bg);color:#effaf7;font:16px/1.5 system-ui,sans-serif}
main{width:min(100%,42rem);border:1px solid #2e4845;border-radius:1.5rem;background:var(--panel);padding:clamp(2rem,7vw,4.5rem);box-shadow:0 2rem 6rem #0005}
.mark{display:inline-flex;align-items:center;gap:.55rem;color:var(--mint);letter-spacing:.16em;font-size:.74rem;font-weight:700;text-transform:uppercase}
.dot{width:.55rem;height:.55rem;border-radius:50%;background:var(--mint)}
h1{font-size:clamp(2.8rem,8vw,5.25rem);line-height:1;letter-spacing:-.07em;margin:.9rem 0 1.15rem}
h1 span{color:var(--mint)}
p{color:var(--muted);max-width:28ch;margin:0}
</style>
</head>
<body><main><div class="mark"><span class="dot" aria-hidden="true"></span> Project site</div>
<h1>GoWave <span>Pro</span></h1>
<p>Self-hosted. Built to run on your server.</p>
</main></body>
</html>
GW_PRO_COVER
    printf '%s\n' "$marker" >"$stage/.gowave-cover"
    chmod 0755 "$stage"
    chmod 0644 "$stage/index.html" "$stage/.gowave-cover"
    mv -T -- "$stage" "$COVER_ROOT"
    if have restorecon; then run restorecon -R "$COVER_ROOT"; fi
)
''')
    replace("COVER_REV=4440c13ec6aaafc8e5528cdeb153f652f69f5380\n", "")

patch_cover_site()

# User subscription URLs can carry credentials; avoid access logging for these hosts.
replace('    server_name $site_domain;\n', '    server_name $site_domain;\n    access_log off;\n')
private_ip_list = '["127.0.0.0/8", "::1/128", "169.254.0.0/16", "fe80::/10"]'
replace(private_ip_list, '["127.0.0.0/8", "::1/128", "169.254.0.0/16", "fe80::/10", '
        '"10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "fc00::/7", "100.64.0.0/10"]')

# Avoid the upstream generic web-registration message in this automated mode.
replace("\n    print_done\n    extended_summary\n", "\n")
credential_line = next(line for line in src.splitlines() if
                       "Keep these panel credentials. They are shown once." in line)
credential_print = next(line for line in src.splitlines() if
                        "'Username:'" in line and '"$password"' in line and line.lstrip().startswith("printf "))
replace(credential_line + "\n" + credential_print + "\n", "")
anchor_auth = r'''    printf 'Authorization: Bearer %s\n' "$jwt" | extended_save_private "$WORK/api-auth"'''
replace(anchor_auth, anchor_auth + r'''
    if [[ $method == register ]]; then
        printf '%s\n%s\n' "$username" "$password" >&8 ||
            die 'Не удалось передать новые данные для входа. Для восстановления: gowave cli.'
    fi
    exec 8>&-''')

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
if sys.argv[4] == "yes":
    replace("    ask_domain\n", '    DOMAIN=${GW_PRO_PANEL:?}\n')
    line = next((line for line in src.splitlines() if line.startswith("    SUB_DOMAIN=$(extended_ask_domain ")), "")
    if not line:
        raise SystemExit("Cannot find expected subscription domain prompt")
    replace(line, '    SUB_DOMAIN=${GW_PRO_SUB:?}')
if sys.argv[2] == "replace":
    # Archived Docker nodes remain stopped; use a distinct fresh subpage project.
    replace("images=$(docker ps -a --format", "images=$(docker ps --format")
    replace("name: gowave-subpage\n", "name: gowave-subpage-${GOWAVE_PRO_REPLACE_ID}\n")
if sys.argv[3] != "default":
    replace('    proxy_http_version 1.1;\n    proxy_set_header Host \\$host;',
            '    proxy_http_version 1.1;\n    proxy_buffer_size 16k;\n    proxy_buffers 4 16k;\n    proxy_busy_buffers_size 32k;\n    proxy_set_header Host \\$host;')
    replace('extended_configure_api() {', r'''gw_apply_client_routing() {
    local request checkfile="$WORK/gw-route-rule"
    extended_api GET /subscription-settings
    request=$(printf '%s' "$EXT_API_BODY" | python3 "$GW_PRO_ROUTE_HELPER" prepare "$GW_PRO_ROUTE_LINK" "$checkfile") ||
        die 'Настройки существующих правил Happ не распознаны. Правила подписок не изменены.'
    # The tester is read-only. Verify GoWave's actual first-match behavior before saving.
    printf '%s' "$request" | curl -q --noproxy '*' -fsS --connect-timeout 3 --max-time 15 \
        -A 'Happ/2.0' -H "@$WORK/api-auth" -H 'Content-Type: application/json' --data-binary @- \
        "http://127.0.0.1:$APP_PORT/api/system/testers/srr-matcher" |
        jq -e --rawfile rulename "$checkfile" --rawfile routing "$GW_PRO_ROUTE_LINK" '
            .response | .matched == true and .matchedRule.name == $rulename
            and ((.outputHeaders | if type == "array" then map({key:.key,value:.value}) | from_entries else . end).routing
                == ($routing | rtrimstr("\n")))' >/dev/null ||
        die 'Другие правила перехватывают Happ или проверка SRR не прошла. Настройки не изменены.'
    extended_api PATCH /subscription-settings "$request"
    extended_api GET /subscription-settings
    printf '%s' "$EXT_API_BODY" | python3 "$GW_PRO_ROUTE_HELPER" verify "$GW_PRO_ROUTE_LINK" "$checkfile" ||
        die 'Не удалось подтвердить опубликованный профиль Happ. Проверьте правила ответов подписок в панели.'
    info 'Маршрутизация подписок Happ настроена. Обновите подписку и переподключитесь.'
}

extended_configure_api() {''')
    replace('    gw_transport_hosts\n    extended_configure_node',
            '    gw_transport_hosts\n    extended_configure_node\n    gw_apply_client_routing')
if sys.argv[5] == "yes":
    replace('extended_configure_api() {', r'''gw_bind_mihomo_template() {
    local request template_id encoded
    extended_api GET /subscription-settings
    request=$(jq -ce --arg template "$GW_PRO_MIHOMO_NAME" '
        .response | select(.uuid | type == "string" and length > 0) |
        select(.responseRules.version == "1") |
        select([.responseRules.rules[] | select(.enabled and .responseType == "MIHOMO")] | length == 1) |
        {uuid, responseRules} |
        (.responseRules.rules[] | select(.enabled and .responseType == "MIHOMO") |
          .responseModifications.subscriptionTemplate) = $template' <<<"$EXT_API_BODY") ||
        die 'Нужно одно активное правило Mihomo. Правила подписок не изменены.'

    extended_api GET /subscription-templates
    template_id=$(jq -er --arg name "$GW_PRO_MIHOMO_NAME" '
        [.response.templates[] | select(.name == $name and .templateType == "MIHOMO")] |
        if length == 0 then "" elif length == 1 then .[0].uuid else error("duplicate template") end' <<<"$EXT_API_BODY") ||
        die 'Не удалось определить шаблон Mihomo.'
    if [[ -z $template_id ]]; then
        extended_api POST /subscription-templates "$(jq -nc --arg name "$GW_PRO_MIHOMO_NAME" '{name:$name,templateType:"MIHOMO"}')"
        template_id=$(jq -er '.response.uuid | strings | select(length > 0)' <<<"$EXT_API_BODY") ||
            die 'GoWave не вернул идентификатор шаблона Mihomo.'
    else
        jq -e --arg uuid "$template_id" '
            .response.templates[] | select(.uuid == $uuid) | .templateType == "MIHOMO"' >/dev/null <<<"$EXT_API_BODY" ||
            die 'Выбранный шаблон не относится к Mihomo.'
    fi
    encoded=$(base64 -w0 -- "$GW_PRO_MIHOMO_FILE")
    extended_api PATCH /subscription-templates "$(jq -nc --arg uuid "$template_id" --arg data "$encoded"         '{uuid:$uuid,encodedTemplateYaml:$data}')"
    jq -e --arg uuid "$template_id" --arg data "$encoded"         '.response.uuid == $uuid and .response.encodedTemplateYaml == $data' >/dev/null <<<"$EXT_API_BODY" ||
        die 'GoWave не подтвердил содержимое шаблона. Правила подписок не изменены.'
    extended_api PATCH /subscription-settings "$request"
    extended_api GET /subscription-settings
    jq -e --arg name "$GW_PRO_MIHOMO_NAME" '
        [.response.responseRules.rules[] | select(.enabled and .responseType == "MIHOMO" and
          .responseModifications.subscriptionTemplate == $name)] | length == 1' >/dev/null <<<"$EXT_API_BODY" ||
        die 'Не удалось подтвердить выбранный шаблон в правиле подписки Mihomo.'
    info "Шаблон $GW_PRO_MIHOMO_NAME записан в панель и выбран для подписок Mihomo."
}

extended_configure_api() {''')
    replace('    gw_transport_hosts\n    extended_configure_node',
            '    gw_transport_hosts\n    extended_configure_node\n    gw_bind_mihomo_template')
file.write_text(src, encoding="utf-8")
GW_PY
# Explicit public ACME permissions, even when the caller uses umask 077.
python3 - "$tmp/install-extended.sh" <<'GW_ACME_WEBROOT'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
def replace(old, new):
    global s
    if s.count(old) != 1:
        raise SystemExit("Unexpected upstream ACME layout; refusing to run")
    s = s.replace(old, new)
replace('extended_configure_nginx() {', r'''gw_prepare_acme_webroot() {
    local p meta
    [[ $ACME_ROOT == /var/www/gowave-acme ]] || die 'Неизвестный каталог ACME.'
    [[ -d /var/www && ! -L /var/www && $(readlink -f -- /var/www) == /var/www ]] || die 'Небезопасный родитель ACME.'
    [[ $(stat -c '%u:%a' -- /var/www) =~ ^0:(700|750|755)$ ]] || die 'Небезопасные права родителя ACME.'
    for p in "$ACME_ROOT" "$ACME_ROOT/.well-known" "$ACME_ROOT/.well-known/acme-challenge"; do
        [[ ! -L $p ]] || die 'Символическая ссылка в ACME webroot.'
        if [[ -e $p ]]; then
            [[ -d $p && $(readlink -f -- "$p") == "$p" && $(stat -c '%u:%a' -- "$p") =~ ^0:(700|750|755)$ ]] || die 'Небезопасный существующий каталог ACME.'
        fi
        install -d -o root -g root -m 0755 -- "$p" || die 'Не удалось подготовить ACME webroot.'
    done
}

gw_probe_http01() (
    local probe token host body
    probe=$(mktemp -- "$ACME_ROOT/.well-known/acme-challenge/gowave-pro-check.XXXXXXXX") || exit 1
    trap 'rm -f -- "$probe"' EXIT
    token="gowave-pro-http01-${probe##*.}"
    printf '%s' "$token" >"$probe" && chmod 0644 "$probe" || exit 1
    for host in "$@"; do
        body=$(curl -q --noproxy '*' --proto '=http' --connect-timeout 3 --max-time 8 -fsS --resolve "$host:80:127.0.0.1" "http://$host/.well-known/acme-challenge/${probe##*/}") || exit 1
        [[ $body == "$token" ]] || exit 1
    done
)

extended_configure_nginx() {''')
replace('        mkdir -p "$ACME_ROOT"', '        gw_prepare_acme_webroot')
replace('    open_firewall\n    run certbot certonly --webroot', """    open_firewall
    gw_prepare_acme_webroot
    gw_probe_http01 "${domains[@]}" || die 'Локальная HTTP-01 проверка не пройдена. Certbot не запущен.'
    run certbot certonly --webroot""")
p.write_text(s, encoding="utf-8")
GW_ACME_WEBROOT
bash -n "$tmp/install-extended.sh"
python3 - "$tmp/install.sh" "$GW_PRO_RESOURCE_PROFILE" <<'GW_RESOURCE_PROFILE'
from pathlib import Path
import sys
installer = Path(sys.argv[1])
code = installer.read_text(encoding="utf-8")
panel_preview = next(line for line in code.splitlines() if "Панель:   https://$DOMAIN$PANEL_BASE_PATH" in line)
assert code.count(panel_preview) == 1
code = code.replace(panel_preview, panel_preview.replace("$DOMAIN$PANEL_BASE_PATH", "$DOMAIN"))
if sys.argv[2] == "light":
    anchor = "\nDATABASE_URL=gowave.db\n"
    if code.count(anchor) != 1:
        raise SystemExit("Unexpected GoWave .env template; refusing to run")
    settings = "JOB_WORKERS=2\nNODE_STATS_POLL_INTERVAL=30s\nSUB_USER_CACHE_SIZE=512\n"
    code = code.replace(anchor, anchor + settings)
def harden_anchor(old, new):
    if code.count(old) != 1:
        raise SystemExit(f"Unexpected base installer layout: {old[:70]!r}")
    return code.replace(old, new)

code = harden_anchor('    server_name $names;\n', '    server_name $names;\n    access_log off;\n')
docker_start = code.index('    info "$(t \'Устанавливаю Docker (get.docker.com)')
docker_end = code.index('    run systemctl enable --now docker', docker_start)
code = harden_anchor(code[docker_start:docker_end], '''    info "$(t 'Устанавливаю Docker из проверенного установщика' 'Installing Docker from the verified installer')"
    [ -s "${GW_PRO_DOCKER_BOOTSTRAP:?}" ] || die 'Не найден проверенный установщик Docker.'
    run env LOAD_SCRIPT_COMMIT_SHA=8ad27bd3ac871feabe62f1d926c4067800c1732f sh "$GW_PRO_DOCKER_BOOTSTRAP"
''')
code = harden_anchor('    if ! curl -fsSL --connect-timeout 15 --max-time 180 --retry 2 -o "$installer" "$NODE_INSTALL_URL"; then',
                     '    if ! cp -- "${GW_PRO_NODE_BOOTSTRAP:?}" "$installer"; then')
code = harden_anchor('    if ! SECRET_KEY="$secret" NODE_PORT="$port" sh "$installer"; then',
                     '    if ! SECRET_KEY="$secret" NODE_PORT="$port" GOWAVE_NODE_VERSION=v1.1.7 sh "$installer"; then')
installer.write_text(code, encoding="utf-8")
GW_RESOURCE_PROFILE
# The original installer consumes and rechecks the verified local release.
python3 - "$tmp/install.sh" <<'GW_PIN_RELEASE'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
old = """        curl -fsSL --retry 3 -o "$dir/$file" "$(release_url "$file")" || die "$(t 'Не удалось скачать' 'Could not download') $file" """
old = old.rstrip()
new = """        [ -f "${GW_PRO_PANEL_RELEASE:?}/$file" ] && [ ! -L "$GW_PRO_PANEL_RELEASE/$file" ] &&
            cp -- "$GW_PRO_PANEL_RELEASE/$file" "$dir/$file" || die "Не найден проверенный файл релиза: $file" """
if s.count(old) != 1:
    raise SystemExit("Unexpected upstream release downloader; refusing to run")
p.write_text(s.replace(old, new.rstrip()), encoding="utf-8")
GW_PIN_RELEASE
# Make the root-owned public frontend readable by the unprivileged panel
# service, independent of the installer's private umask.
python3 - "$tmp/install.sh" <<'GW_FRONTEND_MODE'
from pathlib import Path
import sys
p=Path(sys.argv[1])
s=p.read_text(encoding="utf-8")
def replace(old,new):
    global s
    if s.count(old)!=1:
        raise SystemExit("Unexpected upstream frontend layout")
    s=s.replace(old,new)
replace('    mkdir -p "$INSTALL_DIR/frontend"', r'''    [ ! -L "$INSTALL_DIR/frontend" ] || die 'Небезопасная ссылка frontend.'
    if [ -e "$INSTALL_DIR/frontend" ]; then
        [ -d "$INSTALL_DIR/frontend" ] &&
            [ "$(stat -c '%u' -- "$INSTALL_DIR/frontend")" = 0 ] ||
            die 'Небезопасный владелец frontend.'
    fi
    install -d -o root -g root -m 0755 "$INSTALL_DIR/frontend"''')
replace('    mkdir -p "$INSTALL_DIR/frontend/dist.new"',
        '    install -d -o root -g root -m 0755 "$INSTALL_DIR/frontend/dist.new"')
replace('    start_native\n    FRESH_ROLLBACK=false',
        '    start_native\n    if [ "$EXTENDED" = true ]; then\n        runuser -u gowave -- test -r "$INSTALL_DIR/frontend/dist/index.html" || die "Служба не может прочитать интерфейс GoWave."\n    fi\n    FRESH_ROLLBACK=false')
p.write_text(s,encoding="utf-8")
GW_FRONTEND_MODE
# Ubuntu may grant syslog group write access to /var/log. Keep installer
# logs in a root-controlled parent instead of changing OS permissions.
python3 - "$tmp/install.sh" <<'GW_PIN_INSTALL_LOG'
from pathlib import Path
import sys
p = Path(sys.argv[1])
s = p.read_text(encoding="utf-8")
for old, new in (
    ("LOG=/var/log/gowave-install.log", "LOG=/root/gowave-pro-install.log"),
    ('    : >>"$LOG"', '    (umask 077; : >>"$LOG")'),
    ('    WORK=$(mktemp -d)', '    WORK=$(umask 077; mktemp -d -- /root/gowave-upstream.XXXXXXXX)'),
    ('run env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"',
     'run env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=300 install -y "$@"'),
):
    if s.count(old) != 1:
        raise SystemExit("Unexpected upstream log handling; refusing to run")
    s = s.replace(old, new)
p.write_text(s, encoding="utf-8")
GW_PIN_INSTALL_LOG
bash -n "$tmp/install.sh"
open_install_receipt
phase_print 'Запускаю готовый модуль предварительной проверки.'
run_packaged_preflight
phase_print 'Проверяю закреплённые установщики Docker и ноды.'
prepare_verified_bootstraps
phase_print 'Загружаю и сверяю бинарник и интерфейс выбранного релиза GoWave до остановки служб.'
prepare_verified_panel_release

# Run package resolution before stopping any existing services.
check_resolute_packages

# DNS can change while the upstream files are fetched.
if [[ $GW_PRO_DOMAIN_PRESET == yes ]]; then
  check_dns_plan "$GW_PRO_PANEL" "$GW_PRO_SUB" "${gw_ips[@]}" || die 'DNS изменился. Установка отменена.'
fi
if [[ $mode == replace ]]; then
  phase_print 'Повторяю проверку старой панели перед остановкой.'
  replacement_plan
  phase_print 'Сохраняю файлы и останавливаю старую панель.'
  prepare_replacement
  check_archived_host_preflight
  check_ports
  printf '%s\n' upstream-starting >"$backup/phase"
  rollback_enabled=no
fi
phase_print 'Запускаю штатный установщик GoWave.' 

unset GOWAVE_ACTION GOWAVE_CHANNEL GOWAVE_VERSION
gowave_release_args=(--stable --version v1.5.0)
[[ $GW_PRO_PANEL_CHANNEL != dev ]] || gowave_release_args=(--dev)
env -u SHELLOPTS -u BASH_ENV bash "$tmp/install.sh" "${gowave_release_args[@]}" --lang ru --my-next-install-would-be-manual \
  8>&"$receipt_write" {receipt_read}<&- {receipt_write}>&- ||
  die "GoWave завершил установку с ошибкой. Не удаляйте данные. Старая конфигурация: ${backup:-не заменялась}. Лог: /root/gowave-pro-install.log. Для восстановления входа: gowave cli."
exec {receipt_write}>&-

phase_print 'Проверяю Nginx, локальную ноду, сертификаты и таймер продления.'
nginx -t || die 'Проверка конфигурации Nginx не прошла.' 
for unit in nginx gowave gowave-node; do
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

# Verify the actual local health and CORS endpoints, not just a TLS connection.
for key in PANEL_DOMAIN SUB_PUBLIC_DOMAIN; do
  host=$(runtime_domain "$key") || die "Не удалось прочитать домен $key."
  role=panel
  [[ $key != SUB_PUBLIC_DOMAIN ]] || role=subscription
  status_https "$host" "$role" ||
    die "Не прошла локальная проверка HTTPS ($role). Не переустанавливайте панель: запустите --status. Доступ администратора можно восстановить через gowave cli."
  printf 'HTTPS проверен: %s\n' "$host"
done
[[ -z $backup ]] || printf '%s\n' completed >"$backup/phase"
panel=$(runtime_domain PANEL_DOMAIN) || die 'Не удалось прочитать домен панели. Для восстановления входа: gowave cli.'
sub=$(runtime_domain SUB_PUBLIC_DOMAIN) || die 'Не удалось прочитать домен подписок. Для восстановления входа: gowave cli.'
panel_path=$(runtime_panel_path) || die 'Не удалось прочитать путь панели. Для восстановления входа: gowave cli.'
print_install_receipt "$panel" "$panel_path" "$sub" "$receipt_read" ||
  die 'Не удалось показать данные в терминале. Для восстановления входа: gowave cli.'
exec {receipt_read}<&-

phase_print 'Устанавливаю локальный редактор Xray.'
if install_xray_editor; then
  print_editor_hint
else
  printf '%s\n' 'GoWave работает. Редактор поставить не удалось; попробуйте отдельно --install-xray-editor.' >&2
fi
