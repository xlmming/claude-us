from pathlib import Path
import hashlib, json, os, subprocess as sp

b=Path(os.environ['TMPBUILD']).resolve()
assert str(b).startswith('/private/tmp/claudeus-release.')
h=b/'clean'
policy=h/'Library/Application Support/Claude US Launcher/LauncherPolicy.json'
def attempts():
    return json.loads((policy.parent/'CodeState/last.json').read_bytes()).get('attempts')
app=h/'Applications/Claude US.app/Contents/MacOS/Claude US'
cmd=h/'.local/bin/claude'
env={'HOME':str(h),'CFFIXED_USER_HOME':str(h),'PATH':'/usr/bin:/bin'}
def attempt(*args,extra={}):
    return sp.run(args,env={**env,**extra},capture_output=True,timeout=30)
def sha256(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

r=attempt(app,'--check-cli-entry')
print(r.stdout.decode()[:150]);assert r.returncode==0
r=attempt(cmd,'--version',extra={'HTTPS_PROXY':'http://127.0.0.1:1'})
assert r.returncode==78 and not r.stdout and '独立代理' in r.stderr.decode()
assert attempts()==0
print('PASS independent proxy rejected before network, stdout empty')

for key, val in [
    ('ANTHROPIC_BASE_URL', 'https://example.invalid'),
    ('CLAUDE_CODE_USE_BEDROCK', '1'),
    ('CLAUDE_CODE_USE_VERTEX', '1'),
]:
    r=attempt(cmd,'--version',extra={key:val})
    assert r.returncode==78 and not r.stdout and '其他 API 地址或云平台' in r.stderr.decode(), (key, r.returncode, r.stderr)
    assert attempts()==0, (key, attempts())
print('PASS API base URL and Bedrock/Vertex overrides rejected before network, stdout empty')

before_hash = sha256(cmd)
last_json = policy.parent/'CodeState/last.json'
before_last_mtime = os.stat(last_json).st_mtime_ns
before_last_hash = sha256(last_json)
for subcmd in ('update', 'install'):
    r=attempt(cmd, subcmd)
    err_text = r.stderr.decode()
    assert r.returncode==78 and not r.stdout and '不在会话内更新官方 CLI' in err_text and '检查 CLI 更新…' in err_text, (subcmd, r.returncode, r.stderr)
    assert sha256(cmd)==before_hash, (subcmd, 'entry hash changed')
    assert os.stat(last_json).st_mtime_ns==before_last_mtime and sha256(last_json)==before_last_hash, (subcmd, 'last.json modified')
print('PASS G1 update and install subcommands rejected before network with new message, stdout empty, entry hash and last.json unchanged')

previous=policy.read_bytes()
try:
    p=json.loads(previous)
    p['expectedIPv4']='192.0.2.123'
    policy.write_text(json.dumps(p))
    r=attempt(cmd,'--version')
    assert r.returncode==78 and not r.stdout and '不符' in r.stderr.decode()
    assert attempts()==1
    print('PASS unexpected IP rejected in one round, stdout empty')
finally:
    policy.write_bytes(previous)
