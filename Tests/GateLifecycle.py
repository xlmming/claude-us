"""Offline gate lifecycle tests. Only the disposable build has simulated I/O."""
from pathlib import Path
import json, os, subprocess as sp, tempfile, time, shutil
src=Path(__file__).resolve().parents[1]/'Sources'
base=Path(os.environ['TMPBUILD']).resolve()
assert base.parent==Path('/private/tmp') and base.name.startswith('claudeus-release.')
tmp=Path(tempfile.mkdtemp(dir=base,prefix="lifecycle-"))
def once(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)
core=(src/'Core.swift').read_text()
core=core[:core.index('func checkPath()')]+'''
func checkPath() throws {}
func routeKey()->Int { FileManager.default.fileExists(atPath:storage.appendingPathComponent("changed").path) ? 2 : 1 }
func checkRound(_ policy:Policy,limit:TimeInterval) async throws {
    guard (try? canonical(storage.path))?.hasPrefix("/private/tmp/claudeus-release.") == true else {exit(90)}
    try await Task.sleep(for:.milliseconds(80))
    if getenv("TEST_FAILURE") != nil {
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath:storage.appendingPathComponent("child").path) {break}
            try await Task.sleep(for:.milliseconds(20))
        }
        throw Issue("mock failed")
    }
}
'''
(tmp/'Core.swift').write_text(core)
state=(src/'CodeState.swift').read_text()
state=state[:state.index('func verifyCLI(')]+'''
func verifyCLI(_ url:URL, until deadline: ContinuousClock.Instant) throws -> String {
    guard (try? canonical(storage.path))?.hasPrefix("/private/tmp/claudeus-release.") == true else {exit(91)}
    let stamp=try cliFileStamp(url)
    let delay=String(cString:getenv("TEST_DELAY")!)
    guard try CheckProcess.run("/bin/sleep",[delay],until:deadline)==0 else {throw CheckProcess.failed}
    return stamp
}
'''
(tmp/'CodeState.swift').write_text(state)
runner=once((src/'CheckProcess.swift').read_text(),'        var status: Int32 = 0','''
        if path == "/bin/sleep" {
            try String(pid).write(to:storage.appendingPathComponent("child"),atomically:true,encoding:.utf8)
        }
        var status: Int32 = 0''')
(tmp/'CheckProcess.swift').write_text(runner)
gate=tmp/'gate'
sp.run(['swiftc','-swift-version','5',tmp/'Core.swift',tmp/'CodeState.swift',tmp/'CheckProcess.swift',src/'FileAccess.swift',src/'CLIRetry.swift',src/'CodeGate.swift','-o',gate],check=True)
(tmp/'dummy.c').write_text('''#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdlib.h>
int main(void) {
    const char *autoUp = getenv("DISABLE_AUTOUPDATER");
    if(getenv("TEST_DELAY") || !getenv("CLAUDE_CONFIG_DIR") || !autoUp || strcmp(autoUp, "1") != 0) return 80;
    printf("stub-%d", getpid());
    return 0;
}
''')
sp.run(['/usr/bin/cc',tmp/'dummy.c','-o',tmp/'dummy'],check=True)
for name,delay,reason in [('baseline',0.35,None),('policy',1.2,'网络或配置'),('version',1.2,'网络或配置'),
                          ('route',1.2,'网络或配置'),('files',1.2,'文件授权'),('failure',45,'mock failed'),
                          ('timeout',45,'超过时间限制')]:
    h=tmp/name
    root=h/'Library/Application Support/Claude US Launcher'
    (root/'Code US Profile').mkdir(mode=0o700,parents=True)
    (root/'CodeState').mkdir(mode=0o700)
    exe=h/'.local/share/claude/versions/1.2.3'
    exe.parent.mkdir(parents=True)
    shutil.copyfile(tmp/'dummy',exe)
    exe.chmod(0o700)
    policy=root/'LauncherPolicy.json'
    def address(ip):
        policy.write_text(json.dumps(dict(expectedIPv4=ip,approvedBuild="test")))
    address("192.0.2.10")
    ver=root/'CodeVersion'
    ver.write_text('1.2.3')
    env=dict(HOME=str(h),CFFIXED_USER_HOME=str(h),PATH='/usr/bin:/bin',TEST_DELAY=str(delay))
    if name=='failure':env['TEST_FAILURE']='1'
    start=time.monotonic()
    proc=sp.Popen([gate,'--version'],cwd='/',env=env,stdout=sp.PIPE,stderr=sp.PIPE,text=True)
    if name in ['policy','version','route','files']:
        for _ in range(200):
            if (root/'child').exists():break
            time.sleep(.01)
        time.sleep(.4)
        assert (root/'child').is_file() and proc.poll() is None
        if name=='policy':address('192.0.2.11')
        if name=='version':ver.write_text('1.2.4')
        if name=='route':(root/'changed').touch()
        if name=='files':
            p=root/'FileAccess.json'
            p.write_text('{"mode":"strict","folders":[]}')
            p.chmod(0o600)
    out,err=proc.communicate(timeout=21)
    elapsed=time.monotonic()-start
    pid=int((root/'child').read_text())
    try:os.kill(pid,0)
    except ProcessLookupError:pass
    else:raise AssertionError(('verifier still alive',pid))
    last=json.loads((root/'CodeState/last.json').read_bytes())
    if reason:
        assert proc.returncode==78 and not out and reason in err and reason in last['error'],(name,proc.returncode,out,err)
        assert not list((root/'CodeState').glob('session-*'))
    else:
        assert proc.returncode==0 and out=='stub-'+str(proc.pid) and not err and not last.get('error'),(proc.returncode,out,err)
    if name=='failure':assert elapsed<5
    if name=='timeout':assert 15.9<=elapsed<18
    print('PASS',name,round(elapsed,3),'s / no running verifier',flush=True)
