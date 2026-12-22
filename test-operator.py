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
