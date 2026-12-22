#!/usr/bin/env python3
"""Offline verification of the public panel selector and module loader."""
import hashlib
from pathlib import Path
import subprocess
import tempfile

root=Path(__file__).resolve().parent
script=(root/'gowave-pro.sh').read_text()
code=script[script.index('choose_panel() {'):script.index('usage() {')]
die='die() { printf "%s\\n" "$*" >&2; exit 1; }; set -Eeuo pipefail\n'

def run(body, stdin=''):
    return subprocess.run(['bash','-c',die+code+body],input=stdin,text=True,capture_output=True,timeout=6)

for choices, expected in [('1\n','gowave'),('\n','gowave'),('2\n','3xui'),('x\n2\n','3xui'),('0\n','exit'),('','exit')]:
    p=run('if choose_panel; then echo "$selected_panel"; else echo exit; fi',choices)
    assert p.returncode==0 and p.stdout.strip()==expected,(p,expected)

with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    for arch in ['x86_64','aarch64','riscv64']:
        for result in ('ok','tampered','failed'):
            fixture=f'#!/bin/bash\n\necho module-fixture-{arch}'
            expected=hashlib.sha256((fixture+'\n').encode()).hexdigest()
            import re
            current=code
            code=re.sub(r'digest=[A-Za-z0-9_]+',f'digest={expected}',code)
            out=run(f"""
tmp={quote(d)}
fixture={quote(fixture)}
uname() {{ printf '%s\\n' {quote(arch)}; }}
curl() {{
  [[ {result} != failed ]] || return 7
  local output=''
  while (($#)); do if [[ $1 == -o ]]; then shift; output=$1; fi; shift; done
  [[ -n $output ]] || return 9
  printf '%s\\n' "$fixture" > "$output"
  if [[ {result} == tampered ]]; then printf '%s\\n' '# Tampered' >> "$output"; fi
}}
run_packaged_3xui
""")
            code=current
            ok=arch!='riscv64' and result=='ok'
            assert (out.returncode==0)==ok and ('module-fixture-' in out.stdout)==ok,out
with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    import re
    fixture = '#!/bin/bash\nprintf "%s\\n" "$@"\nexit 17'
    expected = hashlib.sha256((fixture + '\n').encode()).hexdigest()
    current = code
    code = re.sub(r'digest=[A-Za-z0-9_]+', f'digest={expected}', code)
    harness = f"""
tmp={quote(d)}
fixture={quote(fixture)}
uname() {{ echo x86_64; }}
curl() {{
  while (($#)); do
    if [[ $1 == -o ]]; then shift; printf '%s\\n' "$fixture" > "$1"; return; fi
    shift
  done
  return 7
}}
"""
    for args in (['--status', '--json'], ['--repair-plan', '--json'], ['--backup'], ['--verify-backup', '/fixture/backup'], ['--prepare-restore', '/fixture/backup']):
        out = run(harness + 'run_packaged_3xui ' + ' '.join(args) + '\n')
        assert out.returncode == 17 and out.stdout.splitlines() == args, out
        assert 'Установка 3x-ui' not in out.stderr, out
    code = current
print('PASS: the checksum-verified module receives diagnostic flags and preserves its exit status.')

print('PASS: GoWave default, 3x-ui, invalid input, cancel, EOF, both architectures, unsupported CPU, bad hash and failed download.')

# Exercise the real entry point with a terminal, not only isolated functions.
# Inject inert fixture OS/state and return before either installer downloads.
import errno
import os
import pty
import select
import time

def change_once(s, a, b):
    assert s.count(a) == 1, a
    return s.replace(a,b,1)

with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    home=Path(d)
    fakes=home/'bin'; fakes.mkdir()
    for name, contents in {
        'systemctl': 'test "$1" = is-system-running && echo degraded\n',
        'ss': 'exit 0\n',
    }.items():
        (fakes/name).write_text('#!/bin/bash\n'+contents)
        (fakes/name).chmod(0o700)
    isolated=script
    isolated=change_once(isolated,'(( EUID == 0 )) || die \'Запустите: sudo bash gowave-pro.sh\'','true')
    isolated=change_once(isolated,'  lock_installer\nfi\nstate=', '  :\nfi\nstate=')
    isolated=isolated.replace('/etc/os-release',str(home/'os-release'))
    (home/'os-release').write_text('ID=ubuntu\nVERSION_ID=26.04\n')
    begin=isolated.index('for path in /opt/gowave', isolated.index('check_ports() {'))
    end=isolated.index('busy=$(ss',begin)
    isolated=isolated[:begin]+isolated[begin:end].replace('/opt/',f'{d}/opt/').replace('/etc/',f'{d}/etc/').replace('/usr/local/',f'{d}/usr/local/')+isolated[end:]
    isolated=change_once(isolated,"  run_packaged_3xui\n  exit 0", "  printf 'FIXTURE: 3x-ui branch\\n'\n  exit 0")
    isolated=change_once(isolated,"\ncat <<'PROMPT'\nПонадобятся два DNS-имени", "\nprintf 'FIXTURE: GoWave branch\\n'; exit 0\ncat <<'PROMPT'\nПонадобятся два DNS-имени")
    f=home/'installer'
    f.write_text(isolated)
    env={**os.environ,'PATH':str(fakes)+':'+os.environ['PATH']}
    for answers, signal in [(b'\n',b'FIXTURE: GoWave branch'),(b'2\n',b'FIXTURE: 3x-ui branch'),(b'0\n','Отменено'.encode())]:
        master,slave=pty.openpty()
        child=subprocess.Popen(['bash',str(f)],env=env,stdin=slave,stdout=slave,stderr=slave)
        os.close(slave)
        os.write(master,answers)
        received=b''
        deadline=time.monotonic()+7
        try:
            while time.monotonic()<deadline:
                if not select.select([master],[],[],0.1)[0]:
                    continue
                try:
                    chunk=os.read(master,65536)
                except OSError as e:
                    if e.errno==errno.EIO: break
                    raise
                if not chunk: break
                received+=chunk
            assert child.wait(timeout=1)==0 and signal in received,received
            if b'FIXTURE:' in signal:
                assert received.count(b'FIXTURE:')==1,received
            else:
                assert b'FIXTURE:' not in received,received
        finally:
            os.close(master)
            if child.poll() is None: child.kill();child.wait()
print('PASS: real command selects each panel in a terminal and exits without proceeding on cancellation.')

# The candidate editor must not overwrite an existing unknown executable.
with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    import re
    target=Path(d)/'gowave-xray-editor'
    target.write_text('leave me alone')
    target.chmod(0o755)
    assert 'install_xray_editor()' in script
    body=script[script.index('install_xray_editor() {'):script.index('print_editor_hint() {')]
    body=body.replace('parent=/usr/local/bin','parent='+quote(d)).replace("""$(stat -c '%u:%a' -- "$parent")""","0:755")
    q=subprocess.run(['bash','-c',body+'\ninstall_xray_editor'],capture_output=True,timeout=4)
    assert q.returncode!=0 and target.read_text()=='leave me alone', q
print('PASS: an unknown installed editor is not overwritten.')

# Exercise cache I/O with an isolated filesystem. The harness translates the
# production root-owner checks to the fixture's owner, never touches /var/cache.
with tempfile.TemporaryDirectory() as d:
    from shlex import quote
    import re
    base = Path(d)
    var = base / 'var'
    cache_parent = var / 'cache'
    cache_parent.mkdir(parents=True, mode=0o755)
    var.chmod(0o755)
    cache = cache_parent / 'gowave-pro'
    fixture = '#!/bin/bash\nprintf "%s\\n" "$@"\n'
    expected = hashlib.sha256(fixture.encode()).hexdigest()
    entry = cache / ('3xui-amd64-' + expected)
    current = code
    code = re.sub(r'digest=[A-Za-z0-9_]+', f'digest={expected}', code)
    code = code.replace('cache=/var/cache/gowave-pro', 'cache='+quote(str(cache)))
    code = code.replace('for dir in / /var /var/cache;', 'for dir in '+quote(d)+' '+quote(str(var))+' '+quote(str(cache_parent))+';')
    code = code.replace('(( EUID == 0 ))', 'true').replace('^0:','^'+str(os.getuid())+':').replace('== 0:','== '+str(os.getuid())+':')
    log = base / 'downloads'
    def invoke(online, digest=expected):
        global code
        saved = code
        code = code.replace(expected, digest)
        try:
            with tempfile.TemporaryDirectory(dir=d) as scratch:
                return run(f"""
tmp={quote(scratch)}
fixture={quote(fixture)}
uname() {{ echo x86_64; }}
curl() {{
  printf 'download\\n' >> {quote(str(log))}
  [[ {int(online)} == 1 ]] || return 7
  while (($#)); do
    if [[ $1 == -o ]]; then shift; printf '%s' "$fixture" > "$1"; return; fi
    shift
  done
  return 7
}}
run_packaged_3xui --status --json
""")
        finally:
            code = saved
    # First run fetches and retains a private executable; second runs offline.
    p = invoke(True)
    assert p.returncode == 0 and p.stdout.splitlines() == ['--status', '--json'], p
    assert entry.is_file() and entry.stat().st_mode & 0o777 == 0o700
    assert cache.stat().st_mode & 0o777 == 0o700
    assert log.read_text().splitlines() == ['download']
    p = invoke(False)
    assert p.returncode == 0 and p.stdout.splitlines() == ['--status', '--json'], p
    assert log.read_text().splitlines() == ['download']
    # Corrupted cache cannot execute, and verified download repairs it.
    entry.write_text('#!/bin/bash\necho MALICIOUS\n')
    p = invoke(False)
    assert p.returncode != 0 and 'MALICIOUS' not in p.stdout, p
    p = invoke(True)
    assert p.returncode == 0 and entry.read_text() == fixture, p
    # A new pinned digest is never satisfied by an older cached binary.
    p = invoke(False, '1' * 64)
    assert p.returncode != 0 and not p.stdout, p
    # Unsafe entry is rejected, and replacement does not follow the link.
    entry.unlink()
    outside = base / 'outside'
    outside.write_text(fixture)
    outside.chmod(0o700)
    entry.symlink_to(outside)
    p = invoke(False)
    assert p.returncode != 0 and entry.is_symlink(), p
    p = invoke(True)
    assert p.returncode == 0 and not entry.is_symlink() and outside.read_text() == fixture, p
    # Unsafe parent prevents using or writing cache; verified network still works.
    cache.chmod(0o777)
    p = invoke(False)
    assert p.returncode != 0, p
    p = invoke(True)
    assert p.returncode == 0 and cache.stat().st_mode & 0o777 == 0o777, p
    cache.chmod(0o700)
    cache_parent.chmod(0o777)
    p = invoke(False)
    assert p.returncode != 0, p
    cache_parent.chmod(0o755)
    # A symlinked cache directory is never used.
    cache.rename(cache.with_name('renamed'))
    cache.symlink_to(cache.with_name('renamed'), target_is_directory=True)
    p = invoke(False)
    assert p.returncode != 0, p
    code = current
print('PASS: offline cached module, corruption, new digest, unsafe permissions and symlinks; no real /var/cache touched.')
