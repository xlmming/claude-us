"""Test the packaged gate and the signed CLI using only a disposable home."""
from pathlib import Path
import os,json,stat,subprocess as sp
b=Path(os.environ['TMPBUILD']).resolve()
assert str(b).startswith('/private/tmp/claudeus-release.')
h=b/'clean'
root=h/'Library/Application Support/Claude US Launcher'
d=root/'Code US Profile'
assert h.resolve()==h and d.resolve()==d and stat.S_IMODE(d.stat().st_mode)==0o700
cmd=h/'.local/bin/claude'
work=h/'fixtureproject'
work.mkdir(exist_ok=True)
env={'HOME':str(h),'CFFIXED_USER_HOME':str(h),'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8',
     'CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC':'1','DISABLE_AUTOUPDATER':'1'}
# FileManager on macOS converts /private/tmp to /tmp.
canonical=str(d).removeprefix('/private')
def invoke(*a, extra=None,deny=None):
    r=sp.run([cmd,*a],cwd=work,env={**env,**(extra or {})},capture_output=True,timeout=40,text=True)
    if deny:
        assert r.returncode==78 and not r.stdout and deny in r.stderr,(deny,r.returncode)
        assert json.loads((root/'CodeState/last.json').read_bytes())['attempts']==0
    else:
        assert r.returncode==0, (r.returncode,len(r.stdout),len(r.stderr))
    return r
default=h/'.claude'
default.mkdir(exist_ok=True)
sentinel=default/'settings.json'
sentinel.write_text('{"env":{"CLAUDE_US_FIXTURE":"untouched"}}')
fallback=h/'.claude.json'
fallback.write_text('{"fixture":"untouched"}')
def stamps():
    return {str(p): (p.stat().st_mtime_ns,p.stat().st_size) for p in [fallback,*default.rglob('*')]}
before=stamps()
for val in (str(default),str(root/'US Profile'),''):
    invoke('--version',extra={'CLAUDE_CONFIG_DIR':val},deny='资料目录')
for key in ('ANTHROPIC_API_KEY','ANTHROPIC_AUTH_TOKEN','CLAUDE_CODE_OAUTH_TOKEN'):
    invoke('--version',extra={key:'dummy'},deny='认证变量')
orig=root/'quarantined'
d.rename(orig)
try:
    invoke('--version',deny='不可用')
    d.symlink_to(default)
    invoke('--version',deny='不可用')
finally:
    if d.is_symlink(): d.unlink()
    orig.rename(d)
try:
    d.chmod(0o755)
    invoke('--version',deny='不可用')
finally:
    d.chmod(0o700)
redirect=d/'settings.json'
redirect.symlink_to(sentinel)
try: invoke('--version',deny='不可用')
finally: redirect.unlink()
print('PASS missing directory, symbolic links, loose permissions, incoming credentials and conflicting profiles rejected before probes',flush=True)
# Write a harmless user-level MCP definition in the test HOME. No server is run.
name='local-test-entry'
invoke('mcp','add','--scope','user',name,'--','/usr/bin/true')
file=d/'.claude.json'
assert file.is_file() and name in json.loads(file.read_bytes())['mcpServers']
assert json.loads((root/'CodeState/last.json').read_bytes())['callerSelectedProfile'] is False
print('PASS native CLI wrote user configuration to Code US Profile/.claude.json',flush=True)
invoke('mcp','remove','--scope','user',name,extra={'CLAUDE_CONFIG_DIR':canonical})
assert name not in json.loads(file.read_bytes()).get('mcpServers',{})
assert json.loads((root/'CodeState/last.json').read_bytes())['callerSelectedProfile'] is True
assert before==stamps() and fallback.read_text()=='{"fixture":"untouched"}'
print('PASS IDE-style invocation used the same setting; default test CLI files unchanged')
