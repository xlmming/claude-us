"""CLI integration with simulated network outages and an actual signed --version.
Run after verify-image.zsh. Only inject transport failures in a temporary build.
"""
from pathlib import Path
import tempfile,os,json,subprocess as sp,time
base=Path(os.environ['TMPBUILD']).resolve()
assert str(base).startswith('/private/tmp/claudeus-release.') and base.is_dir()
home=base/'clean'
storage=home/'Library/Application Support/Claude US Launcher'
version=(storage/'CodeVersion').read_text().strip()
last=storage/'CodeState/last.json'
assert (home/'.local/share/claude/versions'/version).is_file() and last.is_file()
src=Path(__file__).resolve().parent.parent/'Sources'
with tempfile.TemporaryDirectory(prefix='gate-fixture-',dir=base) as tmp:
    tmp=Path(tmp)
    fixture=tmp/'CodeGate.swift'
    old=(src/'CodeGate.swift').read_text()
    anchor='try await checkRound(policy,limit:limit)'
    assert old.count(anchor)==1
    fixture.write_text(old.replace(anchor,'''guard storage.path.contains("claudeus-release.") else { exit(90) }
                // Exercise the complete retry sequence before the actual network call.
                if number < 3 {
                    let prior=CodeResult.read()
                    guard prior?.attempts == 77 else {exit(91)}
                    throw TemporaryProbeFailure()
                }
                try await checkRound(policy,limit:limit)'''))
    binary=tmp/'TestGate'
    sp.run(['swiftc','-swift-version','5',src/'Core.swift',src/'CheckProcess.swift',src/'CodeState.swift',src/'FileAccess.swift',src/'CLIRetry.swift',fixture,'-o',binary],check=True)
    last.write_text(json.dumps({'version':version,'at':0,'attempts':77}))
    env={'CFFIXED_USER_HOME':str(home),'HOME':str(home),'PATH':'/usr/bin:/bin'}
    start=time.monotonic()
    r=sp.run([binary,'--version'],env=env,timeout=20,capture_output=True,text=True)
    elapsed=time.monotonic()-start
    result=json.loads(last.read_bytes())
    print('exit',r.returncode,'rounds',result.get('attempts'),'elapsed',round(elapsed,2))
    assert r.returncode==0 and not r.stderr and r.stdout.strip()==version+' (Claude Code)'
    assert result.get('error') is None and result.get('attempts')==3
    print('PASS two simulated temporary failures, live round 3, clean version output')
