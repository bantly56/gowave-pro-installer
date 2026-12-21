#!/usr/bin/env python3
"""Exercise the CLI and opt-in prompt with a fake HTTPS client; no network."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent
script = root / "gowave-pro.sh"

with tempfile.TemporaryDirectory(prefix="gowave-chebur-fixture-") as directory:
    fixture = Path(directory)
    requests = fixture / "requests"
    curl = fixture / "curl"
    curl.write_text("""#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys
a = sys.argv[1:]
assert a[0] == "-q"
assert "--location" not in a
assert a[-1] == "https://cheburcheck.ru/api/v1/check"
ip = a[a.index("--data-urlencode") + 1].removeprefix("target=")
with Path(os.environ["GW_TEST_REQUESTS"]).open("a") as out:
    print(ip, file=out)
if ip == "4.2.2.2":
    sys.exit(22)
if ip == "9.9.9.9":
    print("not JSON")
elif ip == "8.8.4.4":
    print(json.dumps({"target":"8.8.8.8","blocked":False}))
elif ip == "208.67.220.220":
    print(json.dumps({"target":ip,"blocked":False,"blocked_subnets":["208.67.220.0/24"]}))
else:
    print(json.dumps({"target":ip,"blocked":ip == "1.1.1.1","blocked_subnets":None,"id":"omit-me"}))
""")
    curl.chmod(0o755)
    env = {**os.environ, "PATH": f"{fixture}:{os.environ['PATH']}", "GW_TEST_REQUESTS": str(requests)}

    def run(args, status, **opts):
        p = subprocess.run(["bash", *args], env=env, text=True, capture_output=True, timeout=15, **opts)
        assert p.returncode == status, (p.returncode, p.stdout, p.stderr)
        assert "omit-me" not in p.stdout + p.stderr
        return p.stdout, p.stderr

    def cli(*ips, status=0):
        return run([str(script), "--check-ip", *ips], status)

    for ip in ("127.0.0.1", "192.168.0.1", "224.1.1.1", "ff00::1", "fe80::1%lo", "example.com"):
        cli("8.8.8.8", ip, status=2)
    assert not requests.exists()
    output, _ = cli("1.1.1.1", "2001:4860:4860:0:0:0:0:8888")
    assert "найден в списках" in output and "совпадений в списках не найдено" in output
    assert requests.read_text().splitlines() == ["1.1.1.1", "2001:4860:4860::8888"]
    assert "найден в списках" in cli("208.67.220.220")[0]
    for ip in ("4.2.2.2", "9.9.9.9", "8.8.4.4"):
        output, error = cli(ip, "8.8.8.8", status=2)
        assert "результат недоступен" in error and "совпадений в списках не найдено" in output

    helpers = script.read_text().split("check_dns_plan() {", 1)[0]
    requests.unlink()
    run(["-c", helpers + "offer_chebur_ip_check"], 0, input="\n")
    assert not requests.exists()
    run(["-c", helpers + "offer_chebur_ip_check"], 0, input="yes\n1.1.1.1\n")
    output, error = run(["-c", helpers + "gw_ips=(4.2.2.2); offer_chebur_ip_check"], 0, input="yes\n")
    assert "Установка может продолжиться" in error
    assert requests.read_text().splitlines() == ["1.1.1.1", "4.2.2.2"]

print("Cheburcheck CLI and installer opt-in fixtures passed")
