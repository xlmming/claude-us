"""Verify official entry in all three modes without touching a real user profile."""
from pathlib import Path
import os,uuid,subprocess as sp,json,time,tempfile,shutil
t=Path(os.environ['TMPBUILD']).resolve()
assert t.parent==Path('/private/tmp') and t.name.startswith('claudeus-release.')
h=Path(tempfile.mkdtemp(prefix='native-',dir=t))
d=h/'Library/Application Support/Claude US Launcher'
pr=d/'Code US Profile'
w=h/'Desktop/测试项目'
g=h/'.local/bin/claude'
cfg_dir=Path('..') if Path('../CodeVersion').is_file() else Path.home()/'Library/Application Support/Claude US Launcher'
v=(cfg_dir/'CodeVersion').read_text().strip()
b=h/'.local/share/claude/versions'/v
for item in [pr,w,g.parent,b.parent,d/'CodeState']:
    item.mkdir(parents=True,mode=0o700,exist_ok=True)
sp.run(['cp','-c',Path.home()/'.local/share/claude/versions'/v,b],check=True)
shutil.copy2(t/'Claude US.app/Contents/Helpers/claude-us',g)
for f in ['CodeVersion','LauncherPolicy.json']:shutil.copy2(cfg_dir/f,d/f)
config=d/'FileAccess.json'
def write(mode,temporary=False):
    grant={'id':str(uuid.uuid4()),'path':str(w),'device':w.stat().st_dev,'inode':w.stat().st_ino,'write':False}
    if temporary: grant['expires']=time.time()-978307200+900
    config.write_text(json.dumps({'mode':mode,'folders':[grant] if mode!='normal' else []}))
    config.chmod(0o600)
def check(*args):
    r=sp.run([g,*args],cwd=w,capture_output=True,env={'HOME':str(h),'CFFIXED_USER_HOME':str(h),'LANG':'en_US.UTF-8','PATH':'/usr/bin:/bin','DISABLE_AUTOUPDATER':'1','CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC':'1'},timeout=28,text=True)
    if r.returncode:
        print('failed',args[0],r.returncode,r.stderr[:185]);raise SystemExit(1)
    return json.loads((d/'CodeState/last.json').read_bytes())
write('protected',True)
assert not check('--version')['usedOnce'] and len(json.loads(config.read_bytes())['folders'])==1
assert check('mcp','add','--scope','user','sandbox-fixture','--','/usr/bin/true')['usedOnce']
assert len(json.loads(config.read_bytes())['folders'])==0
print('PASS live --version did not use grant; one native CLI invocation consumed it',flush=True)
write('strict')
assert check('mcp','remove','--scope','user','sandbox-fixture')['fileMode']=='strict'
assert not (h/'.claude.json').exists()
print('PASS strict CLI uses private profile in granted read-only project',flush=True)
write('normal')
assert check('--version')['fileMode']=='normal'
print('PASS normal mode through actual CLI gate',flush=True)

# Verify DISABLE_AUTOUPDATER=1 inside the exec'd CLI child process across all three modes.
src=Path(__file__).resolve().parents[1]/'Sources'
env_tmp=Path(tempfile.mkdtemp(prefix='native-env-',dir=t))
core=(src/'Core.swift').read_text()
core=core[:core.index('func checkPath()')]+'''
func checkPath() throws {}
func routeKey()->Int { 1 }
func checkRound(_ policy:Policy,limit:TimeInterval) async throws {
    guard (try? canonical(storage.path))?.hasPrefix("/private/tmp/claudeus-release.") == true else {exit(90)}
}
'''
(env_tmp/'Core.swift').write_text(core)
state=(src/'CodeState.swift').read_text()
state=state[:state.index('func verifyCLI(')]+'''
func verifyCLI(_ url:URL, until deadline: ContinuousClock.Instant) throws -> String {
    guard (try? canonical(storage.path))?.hasPrefix("/private/tmp/claudeus-release.") == true else {exit(91)}
    return try cliFileStamp(url)
}
'''
(env_tmp/'CodeState.swift').write_text(state)
test_gate=env_tmp/'env-gate'
sp.run(['swiftc','-swift-version','5',env_tmp/'Core.swift',env_tmp/'CodeState.swift',src/'CheckProcess.swift',src/'FileAccess.swift',src/'CLIRetry.swift',src/'CodeGate.swift','-o',test_gate],check=True)
(env_tmp/'print_env.c').write_text('''#include <stdio.h>
#include <stdlib.h>
int main(void) {
    const char *v = getenv("DISABLE_AUTOUPDATER");
    const char *n = getenv("NODE_OPTIONS");
    const char *l = getenv("LC_TIME");
    printf("DISABLE_AUTOUPDATER=%s;NODE_OPTIONS=%s;LC_TIME=%s\\n", v ? v : "UNSET", n ? n : "UNSET", l ? l : "UNSET");
    return 0;
}
''')
eh=env_tmp/'home'
ed=eh/'Library/Application Support/Claude US Launcher'
(ed/'Code US Profile').mkdir(parents=True,mode=0o700)
(ed/'CodeState').mkdir(parents=True,mode=0o700)
ew=eh/'work'
ew.mkdir(parents=True,mode=0o700)
stub=eh/'.local/share/claude/versions/1.0.0'
stub.parent.mkdir(parents=True,mode=0o700)
sp.run(['/usr/bin/cc',env_tmp/'print_env.c','-o',stub],check=True)
stub.chmod(0o700)
(ed/'CodeVersion').write_text('1.0.0\n')
(ed/'LauncherPolicy.json').write_text(json.dumps({'expectedIPv4':'192.0.2.10','approvedBuild':'test'}))
for mode in ('normal','protected','strict'):
    grant={'id':str(uuid.uuid4()),'path':str(ew),'device':ew.stat().st_dev,'inode':ew.stat().st_ino,'write':False}
    ecfg=ed/'FileAccess.json'
    ecfg.write_text(json.dumps({'mode':mode,'folders':[grant] if mode!='normal' else []}))
    ecfg.chmod(0o600)
    r=sp.run([test_gate,'--version'],cwd=ew,capture_output=True,text=True,timeout=20,
             env={'HOME':str(eh),'CFFIXED_USER_HOME':str(eh),'PATH':'/usr/bin:/bin','DISABLE_AUTOUPDATER':'0','NODE_OPTIONS':'--x','LC_TIME':'zh_CN.UTF-8'})
    assert r.returncode==0, (mode, r.returncode, r.stderr)
    assert r.stdout.strip()=='DISABLE_AUTOUPDATER=1;NODE_OPTIONS=UNSET;LC_TIME=UNSET', (mode, r.stdout)
print('PASS DISABLE_AUTOUPDATER=1 and scrubAlways verified in CLI child process across normal, protected, and strict modes',flush=True)
