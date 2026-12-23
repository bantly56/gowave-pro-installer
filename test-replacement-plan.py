#!/usr/bin/env python3
"""Offline regression fixtures: only temporary paths, no system service writes."""
from pathlib import Path
import hashlib, os, re, subprocess, tempfile

script=Path(__file__).with_name('gowave-pro.sh').read_text()
code=script.split("<<'GW_XUI_REPLACEMENT_CHECK'\n",1)[1].split('\nGW_XUI_REPLACEMENT_CHECK',1)[0]
ns={'__name__':'fixture'}; exec(compile(code,'replacement-check','exec'),ns)
# Synthetic fixture source from pinned renderer; fake hostnames and fake tokens.
# Published regression data contains no actual credentials or certificates.
p=Path(__file__).parent
renew=(p/'fixture-xui-renew.service').read_text(); timer=(p/'fixture-xui-renew.timer').read_text(); stream=(p/'fixture-xui-stream.conf').read_text()

def rejects(fn,*args):
    try:fn(*args)
    except (ValueError,OSError):return
    raise AssertionError('unsafe fixture accepted')
for kind in ['modern','legacy','https']:
    h=(p/f'fixture-xui-{kind}.conf').read_text(); st=None if kind=='https' else stream
    ns['verify'](h,st,renew,timer)
    pairs={'panel.example.net':'random-panel-123.example.org','vpn.example.net':'random-vpn.example.org','/11111111111111111111111111111111/':'/abcdef0123456789abcdef0123456789/','/fixtureWS/':'/gowave-ws/','/fixtureX/':'/gowave-xhttp/','/fixtureGRPC/':'/gowave-grpc/'}
    def rep(v):
        for a,b in pairs.items(): v=v.replace(a,b)
        return v
    ns['verify'](rep(h),rep(st) if st else None,rep(renew),timer)
    rejects(ns['verify'],h+'\nserver { listen 80; }\n',st,renew,timer)
    rejects(ns['verify'],h.replace('proxy_pass http://127.0.0.1:17890','proxy_pass http://127.0.0.1:8080'),st,renew,timer)
    rejects(ns['verify'],h,st,renew+'\nExecStartPost=/usr/bin/true\n',timer)
    rejects(ns['verify'],h,st,renew,timer.replace('Persistent=true','Persistent=false'))
    if st: rejects(ns['verify'],h,st.replace('18443','18444'),renew,timer)
main='include /etc/nginx/modules-enabled/*.conf;\nhttp {\n include /etc/nginx/conf.d/*.conf;\n}\n'
conffiles=' /etc/nginx/nginx.conf '+hashlib.md5(main.encode(),usedforsecurity=False).hexdigest()+'\n'
inc='\ninclude /etc/nginx/gowave-xui-stream.conf;\n'
ns['check_main'](main,False,conffiles);ns['check_main'](main+inc,True,conffiles)
rejects(ns['check_main'],main+'server {}\n'+inc,True,conffiles)
rejects(ns['check_main'],main+inc+inc,True,conffiles)
rejects(ns['check_main'],main+inc,False,conffiles)
with tempfile.TemporaryDirectory() as t:
    root=Path(t); f=root/'normal'; f.write_text('fixture'); f.chmod(0o600)
    assert ns['safe_read'](f,os.getuid())=='fixture'
    f.chmod(0o666); rejects(ns['safe_read'],f,os.getuid()); f.chmod(0o600)
    link=root/'link'; link.symlink_to(f); rejects(ns['safe_read'],link,os.getuid())
    os.mkfifo(root/'fifo'); rejects(ns['safe_read'],root/'fifo',os.getuid())
    # The real plan is evaluated with isolated paths and deterministic service inventory.
    plan=script[script.index('replacement_plan() {'):script.index('\narchive_path() {')]
    for prefix in ['/etc/','/opt/','/usr/local/','/var/lib/','/var/www/']:
        plan=plan.replace(prefix,str(root)+prefix)
    def mk(rel,txt=''):
        f=root/rel; f.parent.mkdir(parents=True,exist_ok=True); f.write_text(txt); return f
    for folder in ['etc/x-ui','usr/local/x-ui','var/lib/gowave-xui-https','var/www/gowave-xui-acme']:
        (root/folder).mkdir(parents=True,exist_ok=True)
    mk('etc/nginx/nginx.conf','http {}\n');mk('etc/nginx/conf.d/gowave-xui-https.conf');mk('etc/nginx/gowave-xui-stream.conf')
    stub='''set -eu
    die(){ echo "$*" >&2; exit 1; }
    managed_panel_kind(){ echo 3xui; }
    managed_xui_replacement_https(){ echo https-gateway; }
    systemctl(){ [[ $1 == cat && $2 == x-ui ]]; }
    nginx(){ [[ $1 == -t ]]; }
    '''
    def run():return subprocess.run(['bash','-c',stub+plan+'\nreplacement_plan\n'],capture_output=True,text=True,timeout=5)
    q=run(); assert q.returncode==0,(q.stdout,q.stderr)
    for item in ['gowave-xui-certbot.timer','gowave-xui-certbot.service','gowave-xui-stream.conf','gowave-xui-https.conf','gowave-xui-acme','gowave-xui-https']:assert item in q.stdout
    other=mk('etc/nginx/conf.d/foreign.conf','server {}');q=run();assert q.returncode!=0 and 'foreign.conf' in q.stderr;other.unlink()
    (root/'opt/gowave').mkdir(parents=True);q=run();assert q.returncode!=0 and 'другая панель' in q.stderr
    (root/'opt/gowave').rmdir()
    q=subprocess.run(['bash','-c',stub.replace('echo https-gateway','return 1')+plan+'\nreplacement_plan\n'],capture_output=True,text=True,timeout=5);assert q.returncode!=0 and 'не распознана' in q.stderr
assert script.rindex('  replacement_plan\n') < script.rindex('  prepare_replacement\n')
print('PASS: managed 3x-ui HTTPS gateway/legacy, foreign config, renewal mismatch, symlink/permissions, plan recheck')
