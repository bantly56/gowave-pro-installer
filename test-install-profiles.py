#!/usr/bin/env python3
"""Offline tests for installer profile rendering and Happ SRR isolation."""
import base64
import copy
import importlib.util
import json
import subprocess
import tempfile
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
    free_domains = t / "free.py"
    free_domains.write_text(heredoc("GW_FREE_DOMAINS"), encoding="utf-8")
    good = subprocess.check_output(["python3",str(free_domains),"8.8.8.8"],text=True).split()
    assert len(good)==2 and good[0].startswith("panel-") and good[1].startswith("sub-")
    assert good[0].removeprefix("panel-") == good[1].removeprefix("sub-")
    assert all(value.endswith("-8-8-8-8.sslip.io") for value in good)
    for invalid in ("192.168.10.1","127.0.0.1","224.10.0.1","2001:4860:4860::8888"):
        assert subprocess.run(["python3",str(free_domains),invalid],capture_output=True).returncode != 0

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
    result = subprocess.run(["python3",str(render),str(fixture)],capture_output=True)
    assert result.returncode != 0, "renderer accepted a moved API anchor"
    fixture.write_text('cat <<EOF\nDB_DRIVER=sqlite\nDATABASE_URL=gowave.db\nPANEL_DOMAIN=panel.test\nEOF\n',encoding="utf-8")
    subprocess.run(["python3",str(render),str(fixture)],check=True)
    output = subprocess.check_output(["bash",str(fixture)],text=True)
    for line in ("DB_DRIVER=sqlite","DATABASE_URL=gowave.db","PANEL_DOMAIN=panel.test","JOB_WORKERS=2",
                 "NODE_STATS_POLL_INTERVAL=30s","SUB_USER_CACHE_SIZE=512"):
        assert output.splitlines().count(line)==1

print("PASS: public-IPv4 domain generation, Happ presets, SRR isolation and resource settings.")
