#!/usr/bin/env python3
"""Offline tests for installer profile rendering and Happ SRR isolation."""
import base64
import copy
import errno
import fcntl
import importlib.util
import json
import os
import pty
import subprocess
import tempfile
import termios
from pathlib import Path

root = Path(__file__).resolve().parent
script = (root / "gowave-pro.sh").read_text(encoding="utf-8")
subprocess.run(["bash", "-n", str(root / "gowave-pro.sh")], check=True)

def heredoc(label):
    return script.split(f"<<'{label}'\n", 1)[1].split(f"\n{label}", 1)[0]

catalog = subprocess.check_output(["bash",str(root/"gowave-pro.sh"),"--list-happ-profiles"],text=True)
assert len(catalog.splitlines()) == 6 and "RoscomVPN" in catalog and "PinRouting" in catalog and "Kemko" in catalog
assert subprocess.run(["bash",str(root/"gowave-pro.sh"),"--list-happ-profiles","unexpected"],capture_output=True).returncode != 0

def cli(*args):
    return subprocess.run(["bash", str(root / "gowave-pro.sh"), *map(str, args)],
                          text=True, capture_output=True, timeout=8)

listing = cli("--list-routing-profiles")
assert listing.returncode == 0 and catalog.rstrip() in listing.stdout
assert "Весь трафик через VPN" in listing.stdout and "Каталог Happ (пункт 6)" in listing.stdout
assert listing.stdout.count("CatFeth Quantum") == 3
assert cli("--list-routing-profiles", "extra").returncode != 0
assert cli("--check-happ-profile").returncode != 0

with tempfile.TemporaryDirectory() as name:
    t = Path(name)
    # Exercise the production --check entry point with OS data and system tools
    # isolated from the runner. No privileged operations or real APT calls.
    fakebin = t / "bin"
    fakebin.mkdir()
    fake_env = {**os.environ, "PATH": f"{fakebin}:{os.environ['PATH']}", "APT_LOG": str(t / "apt.log")}
    for name, body in (
        ("systemctl", 'test "$1" = is-system-running && echo degraded\n'),
        ("ss", 'exit 0\n'),
        ("apt-get", 'printf "%s\\n" "$*" >>"$APT_LOG"\ncase "$*" in *update) exit "${APT_UPDATE_RESULT:-0}";; *) exit "${APT_SIM_RESULT:-0}";; esac\n'),
    ):
        f = fakebin / name
        f.write_text("#!/usr/bin/env bash\n" + body)
        f.chmod(0o755)
    os_release = t / "os-release"
    isolated = script.replace("/etc/os-release", str(os_release))
    begin = isolated.index("for path in /opt/gowave", isolated.index("check_ports() {"))
    end = isolated.index("busy=$(ss", begin)
    guard = isolated[begin:end].replace("/opt/", str(t / "opt") + "/").replace("/etc/", str(t / "etc") + "/").replace("/usr/local/", str(t / "usr/local") + "/")
    isolated = isolated[:begin] + guard + isolated[end:]
    isolated_script = t / "isolated-gowave.sh"
    isolated_script.write_text(isolated, encoding="utf-8")
    for distro, version, ok in (
        ("ubuntu", "26.04", True), ("ubuntu", "24.04", True), ("debian", "12", True),
        ("ubuntu", "26.10", False), ("debian", "13", False), ("ubuntu", "26.04.1", False),
    ):
        os_release.write_text(f'ID={distro}\nVERSION_ID="{version}"\nPRETTY_NAME="Fixture {distro} {version}.1"\n')
        p_check = subprocess.run(["bash", str(isolated_script), "--check"], env=fake_env, text=True, capture_output=True, timeout=5)
        assert (p_check.returncode == 0) == ok, p_check
        assert ("Проверка пройдена" in p_check.stdout) == ok, p_check
        assert not (t / "apt.log").exists(), "--check must not call apt-get"

    # Leftovers must block a clean install even when no port is listening.
    os_release.write_text('ID=ubuntu\nVERSION_ID=26.04\n')
    for leftover in ('usr/local/x-ui', 'etc/systemd/system/x-ui.service',
                     'etc/systemd/system/gowave.service', 'etc/systemd/system/gowave-node.service'):
        target = t / leftover
        target.parent.mkdir(parents=True, exist_ok=True)
        target.symlink_to(t / 'missing')
        blocked = subprocess.run(["bash", str(isolated_script), "--check"], env=fake_env, text=True, capture_output=True, timeout=5)
        assert blocked.returncode != 0 and leftover in blocked.stderr, blocked
        assert target.is_symlink() and "Проверка пройдена" not in blocked.stdout
        target.unlink()
    assert not (t / "apt.log").exists()

    resolver = script[script.index("check_resolute_packages() {"):script.index("usage() {")]
    prereq = 'die() { printf "%s\\n" "$*" >&2; exit 1; }; phase_print() { :; };\n'
    for version, update_rc, sim_rc, status, expected in (
        ("24.04", "0", "0", 0, []),
        ("26.04", "0", "0", 0, ["-o APT::Update::Error-Mode=any update", "-s install nginx libnginx-mod-stream certbot nftables jq"]),
        ("26.04", "1", "0", 1, ["-o APT::Update::Error-Mode=any update"]),
        ("26.04", "0", "100", 1, ["-o APT::Update::Error-Mode=any update", "-s install nginx libnginx-mod-stream certbot nftables jq"]),
    ):
        apt_log = t / "apt.log"
        apt_log.unlink(missing_ok=True)
        args = ["bash", "-c", prereq + resolver + 'ID=ubuntu VERSION_ID="$1"; check_resolute_packages', "_", version]
        p_resolver = subprocess.run(args, env={**fake_env, "APT_UPDATE_RESULT":update_rc, "APT_SIM_RESULT":sim_rc},
                                    text=True, capture_output=True, timeout=5)
        assert p_resolver.returncode == status, p_resolver
        assert (apt_log.read_text().splitlines() if apt_log.exists() else []) == expected, p_resolver

    free_domains = t / "free.py"
    free_domains.write_text(heredoc("GW_FREE_DOMAINS"), encoding="utf-8")
    good = subprocess.check_output(["python3",str(free_domains),"8.8.8.8","sslip.io"],text=True).split()
    assert len(good)==2 and good[0].startswith("panel-") and good[1].startswith("sub-")
    assert good[0].removeprefix("panel-") == good[1].removeprefix("sub-")
    assert all(value.endswith("-8-8-8-8.sslip.io") for value in good)
    for invalid in ("192.168.10.1","127.0.0.1","224.10.0.1","2001:4860:4860::8888"):
        assert subprocess.run(["python3",str(free_domains),invalid,"sslip.io"],capture_output=True).returncode != 0

    # Exercise the actual shell menu and DNS fallback with offline resolver fixtures.
    free_menu = script[script.index("make_free_domains() {"):script.index("happ_catalog_list() {")]
    prologue = r"""
set -eu
die() { printf '%s\n' "$*" >&2; exit 1; }
check_dns_plan() {
    printf 'DNS %s %s %s\n' "$1" "$2" "$3"
    case "$SCENARIO:$1:$2:$3" in
      primary:panel-*.sslip.io:sub-*.sslip.io:8.8.8.8) return 0 ;;
      fallback:panel-*.xip.nz:sub-*.xip.nz:8.8.8.8) return 0 ;;
      manual:panel.example.org:sub.example.org:8.8.8.8) return 0 ;;
      *) return 1 ;;
    esac
}
"""
    for scenario, answers, passed, tried in (
        ("primary", "2\n8.8.8.8\n", ".sslip.io", ["sslip.io"]),
        ("primary", "\n8.8.8.8\n", ".sslip.io", ["sslip.io"]),
        ("fallback", "2\n8.8.8.8\n", ".xip.nz", ["sslip.io", "xip.nz"]),
        ("manual", "2\n8.8.8.8\n1\nPANEL.example.org.\nSUB.example.org.\n8.8.8.8\n", ".example.org", ["sslip.io", "xip.nz"]),
        ("none", "2\n8.8.8.8\n0\n", "", ["sslip.io", "xip.nz"]),
        ("invalid", "2\n127.0.0.1\n0\n", "", []),
    ):
        result = subprocess.run(
            ["bash", "-c", prologue + free_menu +
             'select_install_domains; printf "CHOSEN %s %s %s\\n" "$GW_PRO_PANEL" "$GW_PRO_SUB" "$GW_PRO_DOMAIN_PRESET"'],
            input=answers, env={**os.environ, "SCENARIO": scenario}, text=True,
            capture_output=True, timeout=5, check=True,
        )
        assert [line.split()[1].split(".", 1)[1] for line in result.stdout.splitlines()
                if line.startswith("DNS ") and not line.endswith(".")] == [
                    *tried, *(["example.org"] if scenario == "manual" else [])
                ], result
        picked = [line.split() for line in result.stdout.splitlines() if line.startswith("CHOSEN ")]
        if passed:
            assert len(picked) == 1 and picked[0][3] == "yes" and all(
                value.endswith(passed) for value in picked[0][1:3]
            ), result
        else:
            assert not picked and "Отменено." in result.stdout, result

    py = t / "routing.py"
    py.write_text(heredoc("GW_HAPP_PROFILE"), encoding="utf-8")
    spec = importlib.util.spec_from_file_location("routing_fixture", py)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    full, lan, ru = (mod.make_profile(x) for x in ("full", "lan", "ru"))
    assert not full["DirectIp"] and not full["DirectSites"]
    assert lan["DirectIp"] and not lan["DirectSites"]
    assert ru["DirectIp"] == lan["DirectIp"] and ru["DirectSites"] == ["domain:ru","domain:su","domain:xn--p1ai"]
    link = mod.encode_profile(ru)
    file = t / "custom.happ"
    file.write_text(link, encoding="utf-8")
    assert mod.load_profile(file) == ru
    json_file = t / "routings with spaces.json"
    private_profile = {**ru, "Name": "PRIVATE_PROFILE_FIXTURE"}
    json_file.write_text(json.dumps(private_profile), encoding="utf-8")
    for profile_file, expected in ((file, link), (json_file, mod.encode_profile(private_profile))):
        checked = cli("--check-happ-profile", profile_file)
        assert checked.returncode == 0, checked.stderr
        assert f"{len(expected)} из 7600" in checked.stdout
        assert "PRIVATE_PROFILE_FIXTURE" not in checked.stdout + checked.stderr and "happ://" not in checked.stdout
    for invalid in (
        '{',
        json.dumps({**ru, "GlobalProxy": 1}),
        json.dumps({**ru, "DirectSites": ["x" * 5900]}),
        json.dumps({**ru, "Geositeurl": "http://example.test/geosite.dat"}),
    ):
        json_file.write_text(invalid, encoding="utf-8")
        checked = cli("--check-happ-profile", json_file)
        assert checked.returncode != 0 and not checked.stdout, checked
    assert cli("--check-happ-profile", t / "nonexistent.json").returncode != 0
    bad_file = t / "bad.happ"
    bad_file.write_text('{"Name":"x","Name":"y","GlobalProxy":"true","DirectIp":[]}')
    try:
        mod.load_profile(bad_file)
        raise AssertionError("duplicate key accepted")
    except ValueError:
        pass

    browser = {"name":"Browser","enabled":True,"conditions":[{"headerName":"accept","operator":"CONTAINS","value":"text/html"}],"responseType":"BROWSER"}
    mihomo = {"name":"Mihomo","enabled":True,"conditions":[{"headerName":"user-agent","operator":"STARTS_WITH","value":"Mihomo/"}],"responseType":"MIHOMO"}
    fallback = {"name":"Fallback Base64","enabled":True,"operator":"AND","conditions":[],"responseType":"XRAY_BASE64",
                "responseModifications":{"headers":{"x-other":"untouched"},"disableHwidCheck":False}}
    settings = {"response":{"uuid":"fixture", "responseRules":{"version":"1","settings":{"disableSubscriptionAccessByPath":False},"rules":[browser,mihomo,fallback]}}}
    pristine = copy.deepcopy(settings)
    body, label = mod.prepare_rules(settings,link)
    rules = body["responseRules"]["rules"]
    assert settings == pristine and rules[:2] == [browser,mihomo] and rules[-1] == fallback
    assert rules[2]["name"] == label and rules[2]["responseType"] == "XRAY_BASE64"
    assert rules[2]["responseModifications"]["headers"] == {"x-other":"untouched","routing":link}
    mod.check_rule({"response":body}, label, link)
    link2=mod.encode_profile(lan)
    body2,label2=mod.prepare_rules({"response":body},link2)
    assert label2==label and len(body2["responseRules"]["rules"])==4
    mod.check_rule({"response":body2},label2,link2)
    invalid=copy.deepcopy(body)
    invalid["responseRules"]["rules"].insert(2,copy.deepcopy(rules[2]))
    try:
        mod.prepare_rules({"response":invalid},link)
        raise AssertionError("duplicate active Happ rules accepted")
    except ValueError:
        pass

    render = t / "resource.py"
    render.write_text(heredoc("GW_RESOURCE_PROFILE"), encoding="utf-8")
    fixture = t / "upstream.sh"
    fixture.write_text('DATABASE_URL=gowave.db\n',encoding="utf-8")
    result = subprocess.run(["python3",str(render),str(fixture),"light"],capture_output=True)
    assert result.returncode != 0, "renderer accepted a moved API anchor"
    preview = '# Панель:   https://$DOMAIN$PANEL_BASE_PATH\n'
    anchors = r''' : <<'FIXED_ANCHORS'
    server_name $names;
    info "$(t 'Устанавливаю Docker (get.docker.com)' 'Installing Docker (get.docker.com)')"
    run systemctl enable --now docker
    if ! curl -fsSL --connect-timeout 15 --max-time 180 --retry 2 -o "$installer" "$NODE_INSTALL_URL"; then
    if ! SECRET_KEY="$secret" NODE_PORT="$port" sh "$installer"; then
FIXED_ANCHORS
'''
    fixture.write_text(preview + anchors + 'cat <<EOF\nDB_DRIVER=sqlite\nDATABASE_URL=gowave.db\nPANEL_DOMAIN=panel.test\nEOF\n',encoding="utf-8")
    subprocess.run(["python3",str(render),str(fixture),"light"],check=True)
    output = subprocess.check_output(["bash",str(fixture)],text=True)
    for line in ("DB_DRIVER=sqlite","DATABASE_URL=gowave.db","PANEL_DOMAIN=panel.test","JOB_WORKERS=2",
                 "NODE_STATS_POLL_INTERVAL=30s","SUB_USER_CACHE_SIZE=512"):
        assert output.splitlines().count(line)==1

    base_patch = fixture.read_text()
    assert "https://$DOMAIN$PANEL_BASE_PATH" not in base_patch
    assert "access_log off;" in base_patch and "GOWAVE_NODE_VERSION=v1.1.7" in base_patch
    assert "get.docker.com" not in base_patch and "GW_PRO_DOCKER_BOOTSTRAP" in base_patch
    downloader = script[script.index("fetch_verified_bootstrap() {"):script.index("check_resolute_packages() {")]
    payload = t / "bootstrap"
    payload.write_text("#!/bin/sh\nprintf success\n")
    import hashlib
    digest = hashlib.sha256(payload.read_bytes()).hexdigest()
    stub = "die(){ exit 1; }; curl(){ while (( $# )); do if [[ $1 == -o ]]; then cp -- \"$PAYLOAD\" \"$2\"; return; fi; shift; done; return 2; };\n"
    entry = stub + downloader + 'fetch_verified_bootstrap https://example.invalid "$1" "$2"'
    for checksum, rc in ((digest, 0), ("0"*64, 1)):
        proc = subprocess.run(["bash","-c",entry,"_",checksum,str(t/"dl")],capture_output=True,
                              env={**os.environ,"PAYLOAD":str(payload)},timeout=5)
        assert proc.returncode == rc, proc
    assert "access_log off;" in heredoc("GW_PY")
    assert '"192.168.0.0/16"' in heredoc("GW_PY")

    def controlling_tty(slave):
        os.setsid()
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        os.close(slave)

    receipts = script[script.index("open_install_receipt() {"):script.index("status_record() {")]
    # Verify the credential handoff is after verified registration, and the final
    # TTY write is after the installation and all explicit verification stages.
    patch = heredoc("GW_PY")
    assert 'anchor_auth + ' in patch and '$method == register' in patch
    assert script.rindex("print_install_receipt ") > script.rindex("HTTPS проверен")
    assert script.rindex("print_install_receipt ") > script.rindex("Автопродление TLS:")
    receipt_harness = r"""
set -eu
die() { printf '%s\n' "$*" >&2; exit 1; }
tmp=$1
open_install_receipt
test ! -e "$tmp/.install-receipt"
bash -c 'if [[ $1 != absent ]]; then printf "admin_deadbeef00\nGw4-%040d\n" 0 >&8; fi' _ "$2" \
  8>&"$receipt_write" {receipt_read}<&- {receipt_write}>&-
exec {receipt_write}>&-
[[ $2 != failure ]] || exit 7
print_install_receipt panel.example.org /random-path/ sub.example.org "$receipt_read"
"""
    test_pass = "Gw4-" + "0" * 40
    for scenario in ("success", "failure", "absent"):
        master, slave = pty.openpty()
        try:
            proc = subprocess.Popen(
                ["bash", "-c", receipts + receipt_harness, "_", str(t), scenario],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, pass_fds=(slave,),
                preexec_fn=lambda: controlling_tty(slave),
            )
            os.close(slave)
            slave = None
            out, err = proc.communicate(timeout=5)
            data = bytearray()
            while True:
                try:
                    chunk = os.read(master, 8192)
                    if not chunk:
                        break
                    data.extend(chunk)
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
                    break
            terminal = data.decode()
            assert test_pass.encode() not in out + err, (out, err)
            assert not (t / ".install-receipt").exists()
            if scenario == "success":
                assert proc.returncode == 0 and terminal.count(test_pass) == 1, (terminal, err)
                assert "https://panel.example.org/random-path/" in terminal
                assert "https://panel.example.org/" in terminal and "https://sub.example.org/" in terminal
            elif scenario == "absent":
                assert proc.returncode == 0 and "gowave cli" in terminal and "Пароль:" not in terminal, (terminal, err)
            else:
                assert proc.returncode == 7 and not terminal, (terminal, err)
        finally:
            os.close(master)
            if slave is not None:
                os.close(slave)

    # Exercise the actual cover-stage replacement with an upstream-shaped stub.
    cover_patch = heredoc("GW_PY")
    cover_patch = cover_patch[:cover_patch.index("# User subscription URLs")]
    cover_src = t / "cover-input.sh"
    cover_src.write_text("""COVER_REV=4440c13ec6aaafc8e5528cdeb153f652f69f5380
extended_stage_site() (
    curl https://example.invalid/never-download
)

extended_wait_https() { :; }
""", encoding="utf-8")
    subprocess.run(["python3", "-", str(cover_src)], input=cover_patch +
                   'file.write_text(src, encoding="utf-8")\n', text=True, check=True)
    subprocess.run(["bash", "-n", str(cover_src)], check=True)
    wanted = t / "site"
    def build_cover(path):
        return subprocess.run(
            ["bash", "-c", 'set -eu; source "$1"; COVER_ROOT=$2; '
             't() { printf "%s" "$1"; }; have() { return 1; }; '
             'die() { printf "%s\\n" "$*" >&2; exit 1; }; '
             'info() { printf "%s\\n" "$*"; }; curl() { exit 44; }; '
             'extended_stage_site', "_", str(cover_src), str(path)],
            text=True, capture_output=True, timeout=5,
        )

    good = build_cover(wanted)
    assert good.returncode == 0 and "GoWave Pro" in good.stdout, good
    page = (wanted / "index.html").read_text()
    assert "<title>GoWave Pro</title>" in page and "https://" not in page
    assert (wanted / ".gowave-cover").read_text() == "gowave-pro-cover-v1\n"
    assert build_cover(wanted).returncode == 0
    unrelated = t / "unrelated"
    unrelated.mkdir()
    (unrelated / "index.html").write_text("keep this")
    assert build_cover(unrelated).returncode == 1
    assert (unrelated / "index.html").read_text() == "keep this"

    # Only the public loader is tested here; the release source stays private.
    import hashlib
    loader = script[script.index("run_packaged_preflight() {"):script.index("prepare_verified_bootstraps() {")]
    good_asset = t / "fake-preflight"
    good_asset.write_text('#!/bin/sh\ncase "$1" in check|check-replace) ;; *) exit 1 ;; esac\n  printf "%s\\n" "$1" >> "$GATE_LOG"\n')
    digest = hashlib.sha256(good_asset.read_bytes()).hexdigest()
    import re
    loader = re.sub(r"digest=[0-9a-f]{64}", "digest=" + digest, loader)
    gate_sh = r"""
set -euo pipefail
tmp=$TARGET
die(){ printf '%s\n' "$*" >&2; exit 1; }
uname(){ printf '%s\n' "$FAKE_ARCH"; }
curl(){
    local out='' url=''
    while (($#)); do
        if [[ $1 == -o ]]; then out=$2; shift 2; else url=$1; shift; fi
    done
    printf '%s\n' "$url" >"$DOWNLOAD_LOG"
    case "$CASE" in network) return 22 ;; esac
    cp -- "$SOURCE_ASSET" "$out"
    case "$CASE" in corrupt) printf 'x' >>"$out" ;; esac
}
""" + loader + "\nrun_packaged_preflight\n"
    for arch, scenario, expected, suffix in (
        ("x86_64", "good", 0, "amd64"), ("aarch64", "good", 0, "arm64"),
        ("x86_64", "corrupt", 1, "amd64"), ("x86_64", "network", 1, "amd64"),
        ("riscv64", "good", 1, None),
    ):
        gate_log = t / "gate.log"
        url_log = t / "url.log"
        gate_log.unlink(missing_ok=True)
        url_log.unlink(missing_ok=True)
        result = subprocess.run(["bash","-c",gate_sh], capture_output=True, text=True, timeout=5,
            env={**os.environ,"TARGET":str(t),"SOURCE_ASSET":str(good_asset),"GATE_LOG":str(gate_log),
                 "DOWNLOAD_LOG":str(url_log),"FAKE_ARCH":arch,"CASE":scenario})
        assert result.returncode == expected, result
        assert gate_log.exists() == (expected == 0)
        if suffix:
            assert url_log.read_text().strip().endswith("/gowave-preflight-linux-" + suffix)
        else:
            assert not url_log.exists()
    gate_log.unlink(missing_ok=True)
    result = subprocess.run(["bash","-c",gate_sh.replace("\nrun_packaged_preflight\n", "\nmode=replace\nrun_packaged_preflight\ncheck_archived_host_preflight\n")],capture_output=True, text=True, timeout=5,
        env={**os.environ,"TARGET":str(t),"SOURCE_ASSET":str(good_asset),"GATE_LOG":str(gate_log),"DOWNLOAD_LOG":str(url_log),"FAKE_ARCH":"x86_64","CASE":"good"})
    assert result.returncode==0 and gate_log.read_text().splitlines()==["check-replace","check"],result
    assert script.rindex("run_packaged_preflight\n") < script.rindex("  prepare_replacement\n")
    assert script.rindex("  prepare_replacement\n") < script.rindex("  check_archived_host_preflight\n") < script.rindex("  rollback_enabled=no\n")
    for args in (["--help"], ["--list-routing-profiles"]):
        assert subprocess.run(["bash",str(root/"gowave-pro.sh"),*args],capture_output=True,timeout=5).returncode == 0

print("PASS: public-IPv4 domain generation, Happ presets, SRR isolation, resource settings and private final receipt.")

# Prepared release is pinned independently of remote mutable SHA256SUMS.
# Exercise both architectures, corrupt files, failed fetch and unsupported arch.
with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    import hashlib,re
    base=Path(d)
    source=script[script.index("prepare_verified_panel_release() {"):script.index("prepare_verified_bootstraps() {")]
    binary=b"fixture-binary"
    frontend=b"fixture-frontend"
    bsha=hashlib.sha256(binary).hexdigest()
    fsha=hashlib.sha256(frontend).hexdigest()
    source=re.sub(r"binary_sha=[0-9a-f]{64}",f"binary_sha={bsha}",source)
    source=re.sub(r"frontend_sha=[0-9a-f]{64}",f"frontend_sha={fsha}",source)
    for arch in ("x86_64","aarch64","unknown"):
        for mode in ("good","bad","offline"):
            target=Path(tempfile.mkdtemp(dir=d))
            harness=f"""
set -euo pipefail
tmp={quote(str(target))}
die() {{ echo "$*" >&2; exit 1; }}
uname() {{ echo {arch}; }}
curl() {{
  [[ {mode} != offline ]] || return 7
  local output=''
  while (($#)); do if [[ $1 == -o ]]; then shift; output=$1; fi; shift; done
  [[ -n $output ]] || return 8
  if [[ {mode} == bad ]]; then printf '%s' broken >"$output"
  elif [[ $output == *frontend.tar.gz ]]; then printf '%s' fixture-frontend >"$output"
  else printf '%s' fixture-binary >"$output"; fi
}}
"""
            p=subprocess.run(["bash","-c",harness+source+"\nprepare_verified_panel_release"],capture_output=True,timeout=5)
            good=arch!="unknown" and mode=="good"
            assert (p.returncode==0)==good,(arch,mode,p)
            if good:
                release=target/"verified-panel-release"
                subprocess.run(["sha256sum","-c","SHA256SUMS"],cwd=release,check=True,capture_output=True)
    patch=heredoc("GW_PIN_RELEASE")
    template=base/"upstream.sh"
    template.write_text('for file in a b; do\n        curl -fsSL --retry 3 -o "$dir/$file" "$(release_url "$file")" || die "$(t \'Не удалось скачать\' \'Could not download\') $file"\ndone\n')
    subprocess.run(["python3","-c",patch,str(template)],check=True)
    assert 'GW_PRO_PANEL_RELEASE' in template.read_text() and 'curl -fsSL' not in template.read_text()
    subprocess.run(["bash","-n",str(template)],check=True)
    assert subprocess.run(["python3","-c",patch,str(template)],capture_output=True).returncode!=0
    assert script.rindex("\nprepare_verified_panel_release\n") < script.rindex("\n  prepare_replacement\n")
print("PASS: fixed GoWave release assets verified for amd64/arm64; offline, tampered, moved-anchor cases rejected before replacement.")

# The installer must never write secrets beneath Ubuntu's group-writable /var/log.
with tempfile.TemporaryDirectory() as d:
    path = Path(d)/"upstream.sh"
    path.write_text('LOG=/var/log/gowave-install.log\n    : >>"$LOG"\n    chmod 600 "$LOG"\n    WORK=$(mktemp -d)\n    run env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"\n')
    patch = heredoc("GW_PIN_INSTALL_LOG")
    subprocess.run(["python3", "-c", patch, str(path)], check=True)
    result=path.read_text()
    assert 'LOG=/root/gowave-pro-install.log' in result
    assert '(umask 077; : >>"$LOG")' in result
    assert '/var/log/' not in result
    assert '/root/gowave-upstream.XXXXXXXX' in result
    assert 'apt-get -o DPkg::Lock::Timeout=300 install -y' in result
    assert '/root/gowave-pro.XXXXXXXX' in script
    assert '/tmp/gowave-pro.XXXXXXXX' not in script
    assert subprocess.run(["python3", "-c", patch, str(path)],capture_output=True).returncode != 0
    assert script.rindex("GW_PIN_INSTALL_LOG\n") < script.rindex("run_packaged_preflight\n")
print("PASS: pinned upstream log relocation to private root-controlled path, exact anchors fail closed.")

# Pinned ACME webroot must work under strict umask and fail before certbot
# on inaccessible HTTP-01 paths. Fixture never touches host /var/www.
with tempfile.TemporaryDirectory() as d:
    t=Path(d)
    script_path=t/'extended.sh'
    script_path.write_text('extended_configure_nginx() {\n        mkdir -p "$ACME_ROOT"\n    open_firewall\n    run certbot certonly --webroot -w "$ACME_ROOT"\n}\n')
    patch=heredoc('GW_ACME_WEBROOT')
    subprocess.run(['python3','-c',patch,str(script_path)],check=True)
    result=script_path.read_text()
    subprocess.run(['bash','-n',str(script_path)],check=True)
    assert 'gw_probe_http01 "${domains[@]}"' in result
    funcs=result[:result.index('extended_configure_nginx() {')]
    parent=t/'var/www'; parent.mkdir(parents=True,mode=0o755)
    funcs=funcs.replace('/var/www',str(parent))
    # Model root ownership while running the fixture as unprivileged user.
    harness=r'''
set -euo pipefail
umask 077
ACME_ROOT=$ROOT
stat(){ if [[ $1 == -c && $2 == '%u:%a' ]]; then printf '0:%s\n' "$(command stat -c '%a' "${@:3}")"; else command stat "$@"; fi; }
install(){ if [[ $1 == -d && $2 == -o && $3 == root && $4 == -g && $5 == root ]]; then shift 5; command install -d "$@"; else command install "$@"; fi; }
die(){ echo "$*" >&2; exit 1; }
curl(){
  [[ $CASE != fail ]] || return 22
  local url=${@: -1}; local file="$ROOT/${url#*/.well-known/}"; file="$ROOT/.well-known/${url#*/.well-known/}"
  [[ $(command stat -c '%a' "$file") == 644 ]] || return 22
  command cat "$file"
}
'''+funcs+'\ngw_prepare_acme_webroot\ngw_probe_http01 panel.example.com sub.example.com\n'
    root_dir=parent/'gowave-acme'
    for case, want in [('good',0),('fail',1)]:
        proc=subprocess.run(['bash','-c',harness],capture_output=True,env={**os.environ,'ROOT':str(root_dir),'CASE':case},timeout=5)
        assert proc.returncode==want,proc
        for path in (root_dir,root_dir/'.well-known',root_dir/'.well-known/acme-challenge'):
            assert path.stat().st_mode & 0o777==0o755
        assert not list((root_dir/'.well-known/acme-challenge').iterdir())
    (root_dir/'.well-known/acme-challenge').rmdir()
    (root_dir/'.well-known/acme-challenge').symlink_to(parent,target_is_directory=True)
    assert subprocess.run(['bash','-c',harness],capture_output=True,env={**os.environ,'ROOT':str(root_dir),'CASE':'good'},timeout=5).returncode!=0
    assert subprocess.run(['python3','-c',patch,str(script_path)],capture_output=True).returncode!=0
print('PASS: ACME webroot readable under umask 077, probe verifies both hosts, 403 and symlink rejected, probes removed.')

# The service is unprivileged; root's frontend parent must be traversable even
# with the caller's private umask. Do not chmod arbitrary paths or links.
with tempfile.TemporaryDirectory() as d:
    t=Path(d)
    f=t/'install.sh'
    f.write_text('    mkdir -p "$INSTALL_DIR/frontend"\n    mkdir -p "$INSTALL_DIR/frontend/dist.new"\n    start_native\n    FRESH_ROLLBACK=false\n')
    patch=heredoc("GW_FRONTEND_MODE")
    subprocess.run(['python3','-c',patch,str(f)],check=True)
    s=f.read_text()
    assert 'runuser -u gowave -- test -r "$INSTALL_DIR/frontend/dist/index.html"' in s
    perms=s.split('    start_native\n')[0]
    root=t/'panel'; root.mkdir()
    harness=r'''
set -eu
umask 077
die(){ echo "$*" >&2; exit 1; }
stat(){ if [[ $1 == -c && $2 == '%u' ]]; then echo 0; else command stat "$@"; fi; }
install(){ if [[ $1 == -d && $2 == -o && $3 == root && $4 == -g && $5 == root ]]; then shift 5; command install -d "$@"; else command install "$@"; fi; }
'''+perms
    env={**os.environ,'INSTALL_DIR':str(root)}
    subprocess.run(['bash','-c',harness],env=env,check=True)
    for p in (root/'frontend',root/'frontend/dist.new'):
        assert p.stat().st_mode & 0o777==0o755
    (root/'frontend').chmod(0o700)
    subprocess.run(['bash','-c',harness],env=env,check=True)
    assert (root/'frontend').stat().st_mode & 0o777==0o755
    (root/'frontend/dist.new').rmdir()
    (root/'frontend').rmdir()
    (root/'frontend').symlink_to(t,target_is_directory=True)
    assert subprocess.run(['bash','-c',harness],env=env,capture_output=True).returncode!=0
    assert subprocess.run(['python3','-c',patch,str(f)],capture_output=True).returncode!=0
print('PASS: frontend explicit modes under umask 077, existing mode repaired, symlink rejected, service read check present.')
