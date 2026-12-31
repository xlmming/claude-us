"""Build in a private disposable directory and exercise an inert test app only."""
from pathlib import Path
import tempfile,os,plistlib,shutil,subprocess as sp,uuid,json
src=Path(__file__).resolve().parent.parent/'Sources'
b=Path(os.environ['TMPBUILD']).resolve()
assert str(b).startswith('/private/tmp/claudeus-release.') and b.is_dir()
home=Path(tempfile.mkdtemp(prefix='sim-',dir=b))
target=home/'FlagCheck.app'
ident='local.claudeus.fixture.'+uuid.uuid4().hex
def run(*cmd):
    sp.run(cmd,check=True)
def once(text,x,y):
    assert text.count(x)==1,x
    return text.replace(x,y)
mac=target/'Contents/MacOS'
mac.mkdir(parents=True)
(target/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=ident,CFBundleExecutable='FlagCheck',CFBundlePackageType='APPL',LSUIElement=True,CFBundleVersion='43',CFBundleShortVersionString='1.8')))
(home/'Flag.swift').write_text('''import AppKit
let app = NSApplication.shared
DispatchQueue.main.asyncAfter(deadline:.now()+75) { app.terminate(nil) }
app.run()
''')
run('swiftc',home/'Flag.swift','-o',mac/'FlagCheck')
run('codesign','-s','-',target)
storage=home/'Library/Application Support/Claude US Launcher'
storage.mkdir(parents=True)
(storage/'Code US Profile').mkdir(mode=0o700)
(storage/'LauncherPolicy.json').write_text(json.dumps({"approvedBuild":"1.0/3","expectedIPv4":"192.0.2.10"}))
app=home/'Harness.app'
bin=app/'Contents/MacOS/Harness'
bin.parent.mkdir(parents=True)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=ident+'.harness',CFBundleExecutable='Harness',CFBundlePackageType='APPL',LSUIElement=True,CFBundleVersion='1')))
gate=b/'Claude US.app/Contents/Helpers/claude-us'
assert gate.is_file()
(app/'Contents/Helpers').mkdir()
shutil.copy2(gate,app/'Contents/Helpers/claude-us')
entry=home/'.local/bin/claude'
entry.parent.mkdir(parents=True)
shutil.copy2(gate,entry)
cfg_dir = src.parent.parent if (src.parent.parent/'CodeVersion').is_file() else Path.home()/'Library/Application Support/Claude US Launcher'
v=(cfg_dir/'CodeVersion').read_text().strip()
versions=home/'.local/share/claude/versions'
versions.mkdir(parents=True)
run('cp','-c',Path.home()/'.local/share/claude/versions'/v,versions/v)
(storage/'CodeVersion').write_text(v)
(storage/'CodeState').mkdir()
(versions/'0.0.7').write_bytes(Path('/bin/sleep').read_bytes())
(versions/'0.0.7').chmod(0o700)
(home/'.lm/userdata').mkdir(parents=True)
(home/'.lm/userdata/settings.json').write_text(json.dumps({'providerInstances':{'claudeAgent':{'driver':'claudeAgent','enabled':True,'config':{'binaryPath':str(entry),'homePath':str(storage/'Code US Profile').removeprefix('/private')}}}}))
s=(src/'Core.swift').read_text().replace('com.anthropic.claudefordesktop',ident)
s=once(s,'base.appendingPathComponent("Applications/Claude.app", isDirectory: true)','home.appendingPathComponent("FlagCheck.app",isDirectory:true)')
s=once(s,'for base in [URL(fileURLWithPath: "/"), home]','for _ in [home]')
s=s.replace('== "Claude"','== "FlagCheck"').replace('/MacOS/Claude','/MacOS/FlagCheck')
s=once(s,'=anchor apple generic and identifier "'+ident+'" and certificate leaf[subject.OU] = "Q6L2SF6YDW"','=identifier "'+ident+'"')
s=once(s,'cfg.activates = true','cfg.activates = false')
a=s.index('func checkIP(')
z=s.index('func preflight()',a)
s=s[:a]+'''var probeFails = false
var probes = 0
func checkIP(_ policy:Policy) async throws {
    probes += 1
    try await Task.sleep(nanoseconds:90_000_000)
    let second = probeFails ? "192.0.2.11" : policy.expectedIPv4
    try await requireBoth(policy.expectedIPv4) { site in
        .address(site == .aws ? policy.expectedIPv4 : second)
    }
}
'''+s[z:]
assert 'Applications/Claude.app' not in s and 'com.anthropic.claudefordesktop' not in s
(home/'FakeCore.swift').write_text(s)
monitor=(src/'CodeMonitor.swift').read_text()
monitor=once(monitor,'status.sessions = codeSessions(version ?? "")','status.sessions = fixtureActive ? SessionList(managed:["fixture"]) : codeSessions(version ?? "")')
(home/'FixtureMonitor.swift').write_text("var fixtureActive=false\n"+monitor)
s=(src/'Launcher.swift').read_text()
s=s[:s.index('@main struct Launcher')]
s=once(s,'NSApp.activate(ignoringOtherApps: true)\n        mainWindow.makeKeyAndOrderFront(nil)','// offscreen')
s=once(s,'let approved=note.runModal() == .alertSecondButtonReturn','let approved=simulateConfirm')
s=once(s,'NSApp.activate(ignoringOtherApps:true)\n        let approved','let approved')
s=once(s,'guard app.terminate() else','guard (simulateRefusal || app.terminate()) else')
s=once(s,'for _ in 0..<80','for _ in 0..<(simulateRefusal ? 2 : 80)')
s=once(s,'model.stage=stage','print("transition",stage,title); model.stage=stage')
s=once(s,'let delays=[2,5,10]','let delays=[1,1,1]')
s+=(src.parent/'Tests/Exercise.swift.txt').read_text()
(home/'Driver.swift').write_text(s)
run('swiftc','-swift-version','5',home/'FakeCore.swift',home/'FixtureMonitor.swift',*[src/(f+'.swift') for f in ('CheckProcess','CodeState','FileAccess','Installation','CLIUpdate','AppUpdate','UpdateView','Settings','AccessView','Panel','MainWindowView')],home/'Driver.swift','-o',bin)
run('/usr/bin/codesign','-s','-',app)
print('Fixture',home,flush=True)
sp.run([bin,'--watch-only'],check=True,timeout=65,env={'HOME':str(home),'CFFIXED_USER_HOME':str(home),'PATH':'/usr/bin:/bin','LANG':'en_US.UTF-8'})
