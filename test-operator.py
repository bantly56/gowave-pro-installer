#!/usr/bin/env python3
"""Offline fixtures for GoWave diagnostic output and backup validation."""
import hashlib
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tarfile
import tempfile

root = Path(__file__).resolve().parent
script = (root / "gowave-pro.sh").read_text(encoding="utf-8")
subprocess.run(["bash", "-n", str(root / "gowave-pro.sh")], check=True)

def execute(args, ok=True, **opts):
    result = subprocess.run(args, text=True, capture_output=True, **opts)
    assert (result.returncode == 0) == ok, (args, result.stderr, result.stdout)
    return result.stdout

with tempfile.TemporaryDirectory(prefix="gowave-fixture-") as directory:
    fixture = Path(directory)
    source = fixture / "source"
    source.mkdir()
    (source / "panel.env").write_text("API_TOKEN=fixture-secret-never-print\n")
    db_path = source / "gowave.db"
    db = sqlite3.connect(db_path)
    assert db.execute("PRAGMA journal_mode=WAL").fetchone()[0] == "wal"
    db.execute("PRAGMA wal_autocheckpoint=0")
    db.execute("CREATE TABLE example (message TEXT)")
    db.execute("INSERT INTO example VALUES ('committed-in-wal')")
    db.commit()
    assert (source / "gowave.db-wal").stat().st_size > 0
    body = script.split("<<'GOWAVE_BACKUP'\n", 1)[1].split("\nGOWAVE_BACKUP", 1)[0]
    body = body.replace('Path("/var/backups/gowave-pro")', f"Path({str(fixture / 'backups')!r})")
    body = body.replace('Path("/opt/gowave/gowave.db")', f"Path({str(db_path)!r})")
    body = body.replace('"/opt/gowave/.env"', repr(str(source / "panel.env")))
    body = body.replace('if os.geteuid() != 0:', 'if False:')
    body = body.replace('identity.st_uid != 0', 'identity.st_uid != os.geteuid()')
    runner = fixture / "backup-fixture.py"
    runner.write_text(body, encoding="utf-8")
    msg = execute([sys.executable, str(runner), "create"])
    assert "fixture-secret" not in msg
    package = next((fixture / "backups").glob("*.tar.gz"))
    assert package.stat().st_mode & 0o777 == 0o600
    assert package.parent.stat().st_mode & 0o777 == 0o700
    execute([sys.executable, str(runner), "verify", str(package)])
    tight = fixture / "low-disk.py"
    tight.write_text(body.replace("DISK_RESERVE = 128 * 1024**2", "DISK_RESERVE = 2 ** 60"))
    execute([sys.executable, str(tight), "verify", str(package)], ok=False)
    execute([sys.executable, str(tight), "prepare", str(package)], ok=False)
    assert not list(package.parent.glob("restore-*"))
    public = execute([sys.executable, str(runner), "prepare", str(package)])
    assert "fixture-secret" not in public
    prepared = next(package.parent.glob("restore-*"))
    assert prepared.stat().st_mode & 0o777 == 0o700
    assert (prepared / "panel.env").stat().st_mode & 0o777 == 0o600
    assert (source / "panel.env").read_bytes() == (prepared / "panel.env").read_bytes()
    with tarfile.open(package, "r:gz") as archive:
        assert {"gowave.db","panel.env","manifest.json"} <= set(archive.getnames())
        copied = fixture / "saved.db"
        copied.write_bytes(archive.extractfile("gowave.db").read())
    with sqlite3.connect(copied) as copy:
        assert copy.execute("SELECT message FROM example").fetchone() == ("committed-in-wal",)
    db.close()

    bad = fixture / "bad.tar.gz"
    bad.write_bytes(package.read_bytes()+b"changed")
    Path(str(bad)+".sha256").write_text(Path(str(package)+".sha256").read_text())
    execute([sys.executable, str(runner), "verify", str(bad)], ok=False)
    injected = fixture / "injected.tar.gz"
    with tarfile.open(injected, "w:gz") as archive:
        entry=tarfile.TarInfo("../outside")
        entry.size=1
        archive.addfile(entry,io.BytesIO(b"x"))
    Path(str(injected)+".sha256").write_text(hashlib.sha256(injected.read_bytes()).hexdigest())
    execute([sys.executable, str(runner), "verify", str(injected)], ok=False)
    execute([sys.executable, str(runner), "prepare", str(injected)], ok=False)
    assert len(list(package.parent.glob("restore-*"))) == 1
    assert not (fixture.parent / "outside").exists()

    funcs = script[script.index("runtime_domain() {"):script.index("backup_tool() {")]
    funcs = funcs.replace("(( EUID == 0 )) ||", "true ||")
    status = fixture / "status-fixture.sh"
    status.write_text(r"""set -euo pipefail
""" + funcs + r"""
runtime_domain(){ if [[ $1 == PANEL_DOMAIN ]]; then echo panel.fixture.example; else echo sub.fixture.example; fi; }
runtime_app_port(){ echo 3000; }
nft(){
 if [[ ${FAIL_NFT:-} == yes ]]; then printf '%s' '{"nftables":[]}'; return; fi
 printf '%s' '{"nftables":[{"chain":{"hook":"input","type":"filter"}},{"rule":{"expr":[{"match":{"op":"!=","left":{"meta":{"key":"iifname"}},"right":"lo"}},{"match":{"op":"==","left":{"payload":{"protocol":"tcp","field":"dport"}},"right":2222}},{"counter":{"packets":1,"bytes":42}},{"drop":null}]}}]}'
}
systemctl(){ [[ $* != *failed-fixture* ]]; }
nginx(){ return 0; }
ss(){
 local p=${*: -1}; p=${p##*:}
 if [[ $p == 80 || $p == 443 ]]; then
   printf 'LISTEN 0 4096 0.0.0.0:%s 0.0.0.0:*\n' "$p"
 elif [[ ${FAIL_PORT:-} == "$p" ]]; then
   printf 'LISTEN 0 4096 0.0.0.0:%s 0.0.0.0:*\n' "$p"
 else
   printf 'LISTEN 0 4096 127.0.0.1:%s 0.0.0.0:*\n' "$p"
 fi
}
curl(){
  if [[ $* == *OPTIONS* ]]; then printf '%s' "${SUB_HTTP:-204}"
  else printf '%s' "${PANEL_HTTP:-200}"; fi
  return "${CURL_RC:-0}"
}
openssl(){ return 0; }
status_certificate(){ [[ "${FAIL_CERT:-none}" != "$1" ]]; }
status_report json
""", encoding="utf-8")
    status_pass = execute(["bash", str(status)])
    assert "fixture.example" not in status_pass
    assert all(value == "ok" for value in json.loads(status_pass)["checks"].values())
    status_fail = execute(["bash", str(status)], ok=False, env=dict(os.environ, FAIL_PORT="18502"))
    assert json.loads(status_fail)["checks"]["loopback-tcp18502"] == "failed"

    for env_key, code, check in (
        ("PANEL_HTTP", "302", "panel-https"),
        ("PANEL_HTTP", "403", "panel-https"),
        ("PANEL_HTTP", "503", "panel-https"),
        ("SUB_HTTP", "200", "subscription-https"),
        ("SUB_HTTP", "302", "subscription-https"),
        ("CURL_RC", "60", "panel-https"),
    ):
        result = execute(["bash", str(status)], ok=False, env=dict(os.environ, **{env_key:code}))
        assert json.loads(result)["checks"][check] == "failed"
        assert "fixture.example" not in result

    for host,check in (("panel.fixture.example","panel-served-certificate-14-days"),
                       ("sub.fixture.example","subscription-served-certificate-14-days")):
        result=execute(["bash",str(status)],ok=False,env=dict(os.environ,FAIL_CERT=host))
        checks=json.loads(result)["checks"]
        assert checks[check]=="failed" and checks["certificate-14-days"]=="ok"
        assert "fixture.example" not in result

    no_fw = execute(["bash", str(status)], ok=False, env=dict(os.environ, FAIL_NFT="yes"))
    assert json.loads(no_fw)["checks"]["node-management-firewall"] == "failed"
    no_bind = execute(["bash", str(status)], ok=False, env=dict(os.environ, FAIL_PORT="3000"))
    assert json.loads(no_bind)["checks"]["panel-loopback"] == "failed"

# Exercise the exact end-of-install verification block with inert functions.
# The receipt must not be reached if GoWave or its HTTPS endpoint is unhealthy.
finish = script[script.index("phase_print 'Проверяю Nginx, локальную"):script.index("panel=$(runtime_domain PANEL_DOMAIN) || die", script.index("phase_print 'Проверяю Nginx, локальную"))]
probe = script[script.index("status_https() {"):script.index("status_renew_timer() {")]
harness = """
set -euo pipefail
die(){ printf '%s\\n' "$*" >&2; exit 1; }
phase_print(){ :; }
nginx(){ :; }
systemctl(){ [[ $* != *"${FAILED_UNIT:-never}"* ]]; }
runtime_domain(){ printf 'fixture.example\\n'; }
curl(){
    if [[ $* == *OPTIONS* ]]; then printf '%s' "${SUB_HTTP:-204}"
    else printf '%s' "${PANEL_HTTP:-200}"; fi
    return "${CURL_RC:-0}"
}
backup=''
""" + probe + finish + "\nprintf 'RECEIPT-REACHED\\n'\n"
for env, success in (({}, True), ({"PANEL_HTTP":"302"},False),
                     ({"SUB_HTTP":"503"},False), ({"CURL_RC":"60"},False),
                     ({"FAILED_UNIT":"gowave"},False)):
    result = execute(["bash","-c",harness], ok=success, env=dict(os.environ, **env))
    assert ("RECEIPT-REACHED" in result) == success
print("PASS: final install checks reject stopped GoWave, redirects, HTTP and TLS failures.")
print("PASS: live-WAL SQLite fixture, backup permissions, isolated restore staging, checksum mismatch, unsafe archive and redacted status.")

# Exercise the common report via the real CLI (no installation, root or network).
resources=json.loads(execute(["bash",str(root/"gowave-pro.sh"),"--resources","--json"]))
assert resources["scope"]=="local-host-snapshot" and resources["logical_cpus"]>0
assert len(resources["load_average"])==3
assert resources["memory_mib"]["MemTotal"]>=resources["memory_mib"]["MemAvailable"]>=0
assert set(resources["filesystems"])=={"root","var","opt"}
execute(["bash",str(root/"gowave-pro.sh"),"--resources","extra"],ok=False)
print("PASS: resource CLI returns local numeric data; served certificate failures are separate.")

# Real TLS handshakes on an isolated loopback port using temporary test trust.
import socket
import ssl
import threading
checker = script.split("<<'GOWAVE_CERTIFICATE'\n",1)[1].split("\nGOWAVE_CERTIFICATE",1)[0]
with tempfile.TemporaryDirectory(prefix="gowave-cert-fixture-") as directory:
    fixture=Path(directory)
    for days,hostname,expected in [(30,"panel.fixture.example",True),
                                    (7,"panel.fixture.example",False),
                                    (30,"other.fixture.example",False)]:
        key=fixture/"key.pem"
        cert=fixture/"cert.pem"
        subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes",
                        "-subj","/CN=panel.fixture.example","-addext","subjectAltName=DNS:panel.fixture.example",
                        "-days",str(days),"-keyout",str(key),"-out",str(cert)],
                        check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
        tls_context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls_context.load_cert_chain(cert,key)
        with socket.socket() as listener:
            listener.bind(("127.0.0.1",0))
            listener.listen(1)
            listener.settimeout(8)
            port=listener.getsockname()[1]
            def serve():
                try:
                    sock,_=listener.accept()
                    with sock:
                        with tls_context.wrap_socket(sock,server_side=True): pass
                except (OSError, ssl.SSLError):
                    pass
            thread=threading.Thread(target=serve,daemon=True)
            thread.start()
            local=checker.replace('("127.0.0.1", 443)',f'("127.0.0.1", {port})')
            outcome=subprocess.run([sys.executable,"-c",local,hostname],env=dict(os.environ,SSL_CERT_FILE=str(cert)),capture_output=True,timeout=8)
            thread.join(timeout=9)
            assert not thread.is_alive()
            assert (outcome.returncode==0)==expected, outcome
print("PASS: real loopback TLS accepted trusted valid cert; rejected soon-expiring and wrong-host cert.")

# Simulated 1-vCPU host with low RAM/disk: warning, not installation failure.
resource_body=script.split("<<'GOWAVE_RESOURCES'\n",1)[1].split("\nGOWAVE_RESOURCES",1)[0]
fixture_env="""
import os, shutil
from pathlib import Path
from types import SimpleNamespace
Path.read_text=lambda self: "MemTotal: 1048576 kB\\nMemAvailable: 65536 kB\\nSwapTotal: 0 kB\\nSwapFree: 0 kB\\n"
os.cpu_count=lambda: 1
os.getloadavg=lambda: (2.1,1.3,1.0)
shutil.disk_usage=lambda p: SimpleNamespace(total=10*1024**3,free=100*1024**2)
os.statvfs=lambda p: SimpleNamespace(f_favail=20)
"""
sim=json.loads(execute([sys.executable,"-c",fixture_env+resource_body,"json"]))
assert "available-memory-below-128-mib" in sim["warnings"] and "load-at-or-above-logical-cpus" in sim["warnings"]
assert all(k+"-disk-below-512-mib" in sim["warnings"] and k+"-free-inodes-below-1000" in sim["warnings"] for k in ("root","var","opt"))
print("PASS: resource warnings on simulated small VPS without modifying or failing it.")

# Exercise the new 3x-ui TLS CLI with the two supported managed config shapes.
# Only substitute fixture paths, owner UID and loopback ports; no live service.
with tempfile.TemporaryDirectory(prefix="xui-tls-fixture-") as directory:
    fixture=Path(directory)
    http=fixture/"managed-http.conf"
    stream=fixture/"managed-stream.conf"
    admin="panel.fixture.example"
    vpn="vpn.fixture.example"
    def config(gateway=True):
        addr="127.0.0.1:18444" if gateway else "443"
        http.write_text(f"""server {{
    listen 80;
    server_name {admin};
    location / {{ return 404; }}
}}
server {{
    listen {addr} ssl default_server;
    ssl_reject_handshake on;
}}
server {{
    listen {addr} ssl;
    server_name {admin};
    ssl_certificate /ignored/fullchain.pem;
    location ^~ /PRIVATE_PANEL_VALUE/ {{
        proxy_pass http://127.0.0.1:17890;
    }}
}}
"""+(f"""server {{
    listen 80;
    server_name {vpn};
}}
server {{
    listen {addr} ssl http2;
    server_name {vpn};
    ssl_certificate /ignored/fullchain.pem;
    location / {{ return 404; }}
}}
""" if gateway else ""))
        if gateway:
            stream.write_text(f"""# GoWave Pro dedicated 3x-ui TLS ingress
stream {{
    map $ssl_preread_server_name $gowave_xui_tls_upstream {{
        default "";
        {admin} 127.0.0.1:18444;
        {vpn} 127.0.0.1:18443;
    }}
}}
""")
        else:
            stream.unlink(missing_ok=True)
    def cert(days,names):
        key=fixture/"key.pem"
        pem=fixture/"cert.pem"
        subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes",
                        "-subj",f"/CN={names[0]}","-addext","subjectAltName="+",".join("DNS:"+n for n in names),
                        "-days",str(days),"-keyout",str(key),"-out",str(pem)],
                        check=True,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
        return key,pem
    def invoke(ports, pem, trust=True, success=True):
        # Use the actual public command dispatcher.
        source=script.replace('HTTP = "/etc/nginx/conf.d/gowave-xui-https.conf"',f'HTTP = {str(http)!r}')
        source=source.replace('STREAM = "/etc/nginx/gowave-xui-stream.conf"',f'STREAM = {str(stream)!r}')
        source=source.replace('info.st_uid != 0',f'info.st_uid != {os.getuid()}')
        source=source.replace('socket.create_connection(("127.0.0.1", port), timeout=4)',
                              f'socket.create_connection(("127.0.0.1", {ports!r}[port]), timeout=4)')
        source=source.replace("(( EUID == 0 )) || die 'Запустите --tls-3xui с sudo.'","true")
        path=fixture/"installer.sh"
        path.write_text(source)
        env=dict(os.environ)
        if trust: env["SSL_CERT_FILE"]=str(pem)
        else: env.pop("SSL_CERT_FILE",None)
        result=execute(["bash",str(path),"--tls-3xui","--json"],ok=success,env=env)
        assert not any(v in result for v in (admin,vpn,"PRIVATE_PANEL_VALUE","/ignored/")),result
        return json.loads(result)["checks"]
    def run_tls(gateway, days, names, protocol, trust=True, success=True):
        config(gateway)
        key,pem=cert(days,names)
        context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(pem,key)
        if protocol: context.set_alpn_protocols(["h2"])
        with socket.socket() as sock:
            sock.bind(("127.0.0.1",0)); sock.listen(4); sock.settimeout(8)
            port=sock.getsockname()[1]
            def serve():
                for _ in range(3 if gateway else 1):
                    try:
                        client,_=sock.accept()
                        with client:
                            with context.wrap_socket(client,server_side=True): pass
                    except (OSError, ssl.SSLError):
                        pass
            thread=threading.Thread(target=serve,daemon=True); thread.start()
            checks=invoke({443:port,18444:port},pem,trust,success)
            thread.join(timeout=9)
            assert not thread.is_alive()
        return checks
    ok=run_tls(True,30,[admin,vpn],True)
    assert len(ok)==4 and all(v=="ok" for v in ok.values()),ok
    assert run_tls(False,30,[admin],False)=={"managed-config":"ok","panel-public-tls":"ok"}
    bad=run_tls(True,30,[admin],True,success=False)
    assert bad["vpn-backend-tls"]=="certificate-verification-failed" and bad["panel-public-tls"]=="ok"
    bad=run_tls(True,7,[admin,vpn],True,success=False)
    assert bad["panel-public-tls"]=="expires-within-14-days" and bad["vpn-backend-tls"]=="expires-within-14-days"
    bad=run_tls(True,30,[admin,vpn],False,success=False)
    assert bad["vpn-backend-tls"]=="http2-not-negotiated" and bad["panel-public-tls"]=="ok"
    bad=run_tls(False,30,[admin],False,trust=False,success=False)
    assert bad["panel-public-tls"]=="certificate-verification-failed"
    pem=fixture/"cert.pem"
    config()
    stream.write_text(stream.read_text().replace("18443","18444"))
    assert invoke({},pem,success=False)=={"managed-config":"missing-or-unrecognised"}
    config()
    http.chmod(0o666)
    assert invoke({},pem,success=False)=={"managed-config":"missing-or-unrecognised"}
    http.chmod(0o600)
    http.unlink()
    assert invoke({},pem,success=False)=={"managed-config":"missing-or-unrecognised"}
    config()
    saved=fixture/"saved.conf"; http.rename(saved); http.symlink_to(saved)
    assert invoke({},pem,success=False)=={"managed-config":"missing-or-unrecognised"}
print("PASS: real 3x-ui TLS CLI: gateway and legacy, valid/short-lived/wrong-name/untrusted, HTTP/2, bad route, unsafe or missing config, redaction.")

# Compare GoWave service policy on a synthetic host; report only check labels.
with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    tree=Path(d)/"frontend"
    tree.mkdir()
    tfile=tree/"index.html"; tfile.write_text("test")
    tree.chmod(0o755); tfile.chmod(0o644)
    owned=script[script.index("audit_owned_tree() {"):script.index("audit_gowave() {")].replace("! -user root",f"! -uid {os.getuid()}")
    def tree_check():
        return subprocess.run(["bash","-c",owned+"\naudit_owned_tree "+quote(str(tree))],capture_output=True,timeout=5).returncode
    assert tree_check()==0
    tfile.chmod(0o666); assert tree_check()!=0; tfile.chmod(0o644)
    (tree/"link").symlink_to(tfile); assert tree_check()!=0; (tree/"link").unlink()
    code=script[script.index("audit_gowave() {"):script.index("manage_existing_panel() {")].replace("(( EUID == 0 ))","true")
    recorder=script[script.index("status_record() {"):script.index("status_listener() {")]
    harness=r"""
set -euo pipefail
die(){ exit 1; }
managed_panel_kind(){ echo gowave; }
audit_owned_tree(){ [[ ${BAD_TREE:-no} != yes ]]; }
status_node_firewall(){ :; }
stat(){ if [[ "$*" == *".env"* ]]; then echo 0:640; else echo directory:gowave:0:1770; fi; }
test(){ if [[ "$*" == '-d /opt/gowave/frontend/dist' ]]; then return 0; fi; builtin test "$@"; }
systemctl(){
  if [[ "$1" == is-active ]]; then return 0; fi
  case "$3" in
    --property=User) echo "${BAD_USER:-gowave}";;
    --property=Group) echo gowave;;
    --property=ProtectSystem) echo strict;;
    *) echo yes;;
  esac
}
"""
    result=execute(["bash","-c",harness+recorder+code+"\naudit_gowave json"])
    assert all(v=="ok" for v in json.loads(result)["checks"].values()),result
    result=execute(["bash","-c",harness+recorder+code+"\naudit_gowave json"],ok=False,env=dict(os.environ,BAD_TREE="yes",BAD_USER="root"))
    checks=json.loads(result)["checks"]
    assert checks["systemd-User"]=="failed" and checks["frontend-protected"]=="failed"
print("PASS: effective GoWave service hardening, writable or symlinked frontend, report redaction.")

# Verified backup preflight: count only compatibility findings, never clients'
# names, IDs, secrets or subscription tokens. Original DB remains byte-identical.
import hashlib
with tempfile.TemporaryDirectory(prefix="xui-migration-") as directory:
    fixture=Path(directory)
    backup=fixture/"3xui-20261222T192000Z-abcdefgh"; backup.mkdir(mode=0o700)
    dbfile=backup/"x-ui.db"; digest=backup/"x-ui.db.sha256"
    source=script.replace('root = Path("/var/backups/gowave-3xui")',f'root = Path({str(fixture)!r})')
    source=source.replace("info.st_uid != 0",f"info.st_uid != {os.getuid()}")
    source=source.replace("(( EUID == 0 )) || die 'Запустите --migration-check-3xui с sudo.'","true")
    launcher=fixture/"installer.sh"; launcher.write_text(source)
    identifier="83cce643-0cfb-4444-a947-3b892cd44113"
    private_data="SECRET-NOT-IN-REPORT"
    def replace_inbounds(rows):
        if dbfile.exists(): dbfile.unlink()
        with sqlite3.connect(dbfile) as db:
            db.execute("CREATE TABLE inbounds(protocol TEXT, settings TEXT)")
            db.executemany("INSERT INTO inbounds VALUES(?,?)",[(p,json.dumps({"clients":c})) for p,c in rows])
        dbfile.chmod(0o600)
        digest.write_text(hashlib.sha256(dbfile.read_bytes()).hexdigest()+"\n"); digest.chmod(0o600)
    def check(success=True):
        before=dbfile.read_bytes()
        result=execute(["bash",str(launcher),"--migration-check-3xui",str(backup),"--json"],ok=success)
        assert private_data not in result and identifier not in result
        assert dbfile.read_bytes()==before
        return json.loads(result)
    client={"id":identifier,"email":private_data,"subId":private_data,"expiryTime":0}
    replace_inbounds([("vless",[client]),("trojan",[{"password":private_data,"email":"other"}])])
    report=check(); assert report["checked"] and report["clients"]==2 and report["blockers"]=={},report
    replace_inbounds([("vless",[client,client]),("vmess",[{"expiryTime":-1}]),("vless",[{"id":"bad"}])])
    report=check(False)
    assert report["blockers"]=={"unsupported-protocol":1,"deferred-expiry":1,"invalid-vless-uuid":1},report
    assert report["warnings"]=={"duplicate-email":1,"duplicate-subscription-id":1},report
    digest.write_text("0"*64+"\n")
    report=check(False); assert not report["checked"] and report["blockers"]=={"backup-or-schema-not-verified":1},report
print("PASS: migration preflight verified immutable backup, protocol and client blockers, duplicate warnings, tampered hash and redaction.")

# Configuration snapshot includes only known managed files and matching TLS
# pairs, with separate integrity manifest. No live paths or real secrets.
with tempfile.TemporaryDirectory(prefix="config-snapshot-fixture-") as directory:
    fixture=Path(directory)
    rootdir=fixture/"backups"; rootdir.mkdir(mode=0o700)
    panel=fixture/"x-ui.service"; panel.write_text("fixture unit\n")
    nx=fixture/"managed-nginx.conf"
    certroot=fixture/"certbot"; lineage="fixture.example"
    archive=certroot/"archive"/lineage; archive.mkdir(parents=True)
    live=certroot/"live"/lineage; live.mkdir(parents=True)
    cert=archive/"fullchain1.pem"; key=archive/"privkey1.pem"
    subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-subj","/CN=fixture.example",
                    "-days","30","-keyout",str(key),"-out",str(cert)],check=True,capture_output=True,timeout=10)
    (live/"fullchain.pem").symlink_to(cert); (live/"privkey.pem").symlink_to(key)
    nx.write_text(f"    ssl_certificate {live}/fullchain.pem;\n    ssl_certificate_key {live}/privkey.pem;\n")
    body=script.split("<<'GOWAVE_CONFIG_SNAPSHOT'\n",1)[1].split("\nGOWAVE_CONFIG_SNAPSHOT",1)[0]
    # Replace paths only in the isolated fixture, not in the delivered file.
    body=body.replace('Path("/var/backups/gowave-config")',f'Path({str(rootdir/"gowave-config")!r})')
    body=body.replace('"/etc/systemd/system/x-ui.service"',repr(str(panel)))
    body=body.replace('"/etc/nginx/conf.d/gowave-xui-https.conf"',repr(str(nx)))
    body=body.replace('Path("/var/lib/gowave-xui-https/config")',f'Path({str(certroot)!r})')
    body=body.replace('s.st_uid!=0',f's.st_uid!={os.getuid()}').replace('info.st_uid!=0',f'info.st_uid!={os.getuid()}')
    # Move all other whitelisted production paths away from the test host.
    import re
    body=re.sub(r'"(/(?:etc|opt)/[^"\n]+)"',lambda m:repr(str(fixture/"absent"/m.group(1).lstrip("/"))),body)
    def run_snapshot(*args,ok=True):
        return execute([sys.executable,"-c",body,*map(str,args)],ok=ok)
    source_digests=[hashlib.sha256(f.read_bytes()).hexdigest() for f in (panel,nx,cert,key)]
    output=run_snapshot("create","3xui")
    snapshots=list((rootdir/"gowave-config").glob("config-*"))
    assert len(snapshots)==1 and "Приват" not in output
    bundle=snapshots[0]
    assert bundle.stat().st_mode&0o777==0o700
    assert (bundle/"tls-1-key.pem").stat().st_mode&0o777==0o600
    assert (bundle/"tls-1-key.pem").read_bytes()==key.read_bytes()
    assert "SHA-256" in run_snapshot("verify",bundle)
    assert source_digests==[hashlib.sha256(f.read_bytes()).hexdigest() for f in (panel,nx,cert,key)]
    (bundle/"tls-1-key.pem").write_bytes(b"tamper")
    run_snapshot("verify",bundle,ok=False)
    (live/"privkey.pem").unlink(); (live/"privkey.pem").symlink_to(panel)
    run_snapshot("create","3xui",ok=False)
    assert len(list((rootdir/"gowave-config").glob("config-*")))==1
    # Backup catalog finds the private snapshot, flags incomplete or unsafe files.
    catalog=script.split("<<'GOWAVE_BACKUP_LIST'\n",1)[1].split("\nGOWAVE_BACKUP_LIST",1)[0]
    for name in ("gowave-pro","gowave-3xui","gowave-config"):
        catalog=catalog.replace(f'Path("/var/backups/{name}")',f'Path({str(rootdir/name)!r})')
    catalog=catalog.replace("info.st_uid==0",f"info.st_uid=={os.getuid()}")
    report=json.loads(execute([sys.executable,"-c",catalog,"json"]))
    assert len(report["backups"])==1 and report["backups"][0]["kind"]=="config"
    assert "metadata_present" in report["backups"][0]
    # Catalog reports presence, never asserts integrity of a corrupted snapshot.
    assert "tls-1-key" not in json.dumps(report)
print("PASS: config/TLS snapshot, private modes, verified key pair, tampering, symlink escape, read-only catalog.")

network=json.loads(execute(["bash",str(root/"gowave-pro.sh"),"--network-report","--json"]))
assert network["scope"]=="local-network-settings" and "tcp_congestion_control" in network["settings"]
print("PASS: real CLI network snapshot produces no changes.")

# Restart is opt-in and limited to the exact managed service.
restart=script[script.index("restart_managed_panel() {"):script.index("migration_check_3xui() {")]
restart=restart.replace('[[ -t 0 && -t 1 ]]','true')
harness="set -euo pipefail\ndie(){ exit 1; }; lock_installer(){ :; }; managed_panel_kind(){ echo 3xui; }; systemctl(){ echo CALL:$*; };\n"+restart
for text_input,expected in (("no\n",[]),("RESTART PANEL\n",["CALL:restart x-ui.service","CALL:is-active --quiet x-ui.service"])):
    p=subprocess.run(["bash","-c",harness+"\nrestart_managed_panel 3xui"],text=True,input=text_input,capture_output=True,timeout=5)
    assert p.returncode==0 and [s for s in p.stdout.splitlines() if s.startswith("CALL:")]==expected,p
p=subprocess.run(["bash","-c",harness+"\nrestart_managed_panel gowave"],text=True,input="RESTART PANEL\n",capture_output=True,timeout=5)
assert p.returncode!=0 and "CALL:" not in p.stdout,p
print("PASS: explicit restart confirmation, exact service, changed installation refused.")

# Exercise the exact 3x-ui replacement templates in the existing offline CI job.
subprocess.run([sys.executable, str(root / "test-replacement-plan.py")], check=True)
