import AppKit
import SwiftUI
import Foundation
import Darwin

@main struct FileTests {
    @MainActor static func main() throws {
        let fm=FileManager.default
        let home=try canonical(fm.homeDirectoryForCurrentUser.path)
        guard home.hasPrefix("/private/tmp/claudeus-release."),home.hasSuffix("/files-home") else {exit(50)}
        func dir(_ name:String) throws -> URL {
            let p=URL(fileURLWithPath:home+"/"+name)
            try fm.createDirectory(at:p,withIntermediateDirectories:true)
            return p
        }
        try CodeProfile.prepare()
        let bin=URL(fileURLWithPath:"/usr/bin/true")
        try storePrivate(Data("2.0.0".utf8),to:codeVersionFile)
        func blocked(_ fn:()throws->Void) {
            do {try fn(); fatalError("expected refusal")} catch {}
        }
        let project=try dir("Desktop/Test 项目 (q) \"rw\" = 1")
        let sub=try dir("Desktop/Test 项目 (q) \"rw\" = 1/sub")
        let input=try dir("Documents/只读数据")
        let temp=try dir("Downloads/一次授权")
        let cliWork=try dir(".lm/projects/fixture")
        let keychains=try dir("Library/Keychains")
        let privateDirs=try [dir(".ssh"),dir(".claude"),dir(".lm/userdata"),dir(".codex"),dir("Library/Application Support/Claude"),dir("Desktop/Not approved")]
        func sample(_ url:URL)->String {url.appendingPathComponent("fixture").path}
        for p in privateDirs+[project,sub,input,temp,cliWork] {
            try Data("fixture".utf8).write(to:URL(fileURLWithPath:sample(p)))
        }
        let link=project.appendingPathComponent("redirect")
        try fm.createSymbolicLink(at:link,withDestinationURL:privateDirs[0])
        for d in privateDirs.dropLast(){blocked{_=try FolderGrant(d)}}
        blocked{_=try FolderGrant(link)}
        blocked{_=try FolderGrant(fm.homeDirectoryForCurrentUser)}
        blocked{_=try FolderGrant(CodeProfile.url)}
        print("PASS sensitive and redirected grants refused")
        let grants=try [FolderGrant(input),FolderGrant(project,write:true),FolderGrant(temp,once:true)]
        let policy=FilePolicy(folders:grants)
        var overlap=policy
        overlap.folders.append(try FolderGrant(sub))
        blocked{try overlap.validate()}
        func exercise(_ plan:SandboxPlan, _ args:[String], _ shouldPass:Bool, cwd:String="/") throws {
            let task=Process()
            task.executableURL=URL(fileURLWithPath:SandboxPlan.runner)
            task.arguments=plan.arguments+args
            task.currentDirectoryURL=URL(fileURLWithPath:cwd)
            task.environment=["PATH":"/usr/bin:/bin","HOME":home]
            task.standardInput=FileHandle.nullDevice; task.standardOutput=FileHandle.nullDevice
            task.standardError=FileHandle.nullDevice
            try task.run();task.waitUntilExit()
            if (task.terminationStatus==0) != shouldPass || (shouldPass && task.terminationReason != .exit) {
                print("unexpected sandbox result",plan.mode,args,task.terminationStatus)
                exit(9)
            }
        }
        let externalTmp=URL(fileURLWithPath:home).deletingLastPathComponent().appendingPathComponent("outside-tmp-sentinel")
        try Data("outside".utf8).write(to:externalTmp)
        for mode in [FileMode.protected,.strict] {
            let plan=try SandboxPlan(policy:FilePolicy(mode:mode,folders:grants),bin:bin,eligible:true,working:cliWork.path)
            try plan.preflight(bin)
            for p in privateDirs+[cliWork,link,temp] {
                try exercise(plan,["/bin/cat",sample(p)],false)
                try exercise(plan,["/usr/bin/touch",p.appendingPathComponent("new").path],false)
                try exercise(plan,["/bin/sh","-c",#"/bin/cat "$1"; exit $?"#,"fixture",sample(p)],false)
            }
            try exercise(plan,["/bin/cat",externalTmp.path],false)
            try exercise(plan,["/bin/ls","/private/tmp"],false)
            try exercise(plan,["/bin/mkdir","-p","/private/tmp/claude-\(getuid())"],true)
            try exercise(plan,["/bin/cat",sample(input)],true)
            try exercise(plan,["/usr/bin/touch",input.appendingPathComponent("new").path],false)
            try exercise(plan,["/bin/rm",sample(input)],false)
            try exercise(plan,["/bin/cat",sample(project)],true)
            try exercise(plan,["/usr/bin/touch",sub.appendingPathComponent("new").path],true)
            try exercise(plan,["/usr/bin/touch",CodeProfile.url.appendingPathComponent("ok").path],true)
            try exercise(plan,["/usr/bin/touch",keychains.appendingPathComponent("login.keychain-db").path],true)
            try exercise(plan,["/usr/bin/touch",FilePolicy.file.path],false)
            try exercise(plan,["/bin/ls",cliWork.path],mode == .protected)
            try exercise(plan,["/bin/pwd"],mode == .protected,cwd:cliWork.path)
            try exercise(plan,["/bin/launchctl","managername"],false)
            try exercise(plan,["/usr/bin/open","-Ra","Finder"],false)
            let login=try SandboxPlan(policy:FilePolicy(mode:mode,folders:grants),bin:bin,eligible:false,allowOpen:true,working:cliWork.path)
            // Help exits 1 when the tool can run. No Launch Services lookup,
            // because Finder's bundle is outside strict mode's readable paths.
            let openHelp=["/bin/sh","-c","/usr/bin/open --help >/dev/null 2>&1; test $? -eq 1"]
            try exercise(plan,openHelp,false)
            try exercise(login,openHelp,true)
            if mode == .protected { try exercise(login,["/usr/bin/open","-Ra","Finder"],true) }
            let active=try SandboxPlan(policy:policy,bin:bin,eligible:true,working:temp.path)
            try exercise(active,["/bin/cat",sample(temp)],true)
            try exercise(active,["/usr/bin/touch",temp.appendingPathComponent("new").path],false)
            print("PASS",mode,"read-only, RW, cwd, keychain, tmp/launchctl/open blocked, symlink, child, single use")
        }
        setenv("CURSOR_TRACE_ID","leak",1)
        setenv("__CFBundleIdentifier","com.test.ide",1)
        setenv("TERM_PROGRAM","TestIDE",1)
        setenv("OPENAI_API_KEY","secret",1)
        setenv("SSH_AUTH_SOCK","/tmp/agent.sock",1)
        setenv("TERM","xterm-kitty",1)
        setenv("CLAUDE_CODE_ENTRYPOINT","t3-code",1)
        setenv("NODE_OPTIONS","--require=/tmp/inject.js",1)
        setenv("NODE_EXTRA_CA_CERTS","/tmp/ca.pem",1)
        setenv("NODE_TLS_REJECT_UNAUTHORIZED","0",1)
        setenv("SSL_CERT_FILE","/tmp/cert.pem",1)
        setenv("SSL_CERT_DIR","/tmp/certs",1)
        setenv("LANGUAGE","zh_CN:zh",1)
        setenv("LC_TIME","zh_CN.UTF-8",1)
        setenv("DYLD_INSERT_LIBRARIES","/tmp/lib.dylib",1)
        setenv("JAVA_HOME","/Library/Java/TestJDK",1)
        let baseEnv = ["TZ":"America/New_York","LANG":"en_US.UTF-8","LC_ALL":"en_US.UTF-8","DISABLE_AUTOUPDATER":"1","CLAUDE_CONFIG_DIR":CodeProfile.url.path]
        let scrubPlan=try SandboxPlan(policy:policy,bin:bin,eligible:true,working:cliWork.path)
        let cleaned=try scrubPlan.childEnvironment(base:baseEnv)
        for blockedKey in ["CURSOR_TRACE_ID","__CFBundleIdentifier","TERM_PROGRAM","OPENAI_API_KEY","SSH_AUTH_SOCK"] {
            precondition(cleaned[blockedKey] == nil && getenv(blockedKey) != nil, blockedKey)
        }
        precondition(cleaned["TERM"] == "xterm-256color")
        precondition(cleaned["CLAUDE_CODE_ENTRYPOINT"] == "t3-code")
        precondition(cleaned["TMPDIR"] == scrubPlan.scratch)
        print("PASS environment whitelist scrubbing and TERM/TMPDIR normalization")
        let alwaysScrubbed = ["NODE_OPTIONS","NODE_EXTRA_CA_CERTS","NODE_TLS_REJECT_UNAUTHORIZED","SSL_CERT_FILE","SSL_CERT_DIR","LANGUAGE","LC_TIME","DYLD_INSERT_LIBRARIES"]
        for mode in FileMode.allCases {
            let modePlan = try SandboxPlan(policy:FilePolicy(mode:mode,folders:grants),bin:bin,eligible:true,working:cliWork.path)
            let modeEnv = try modePlan.childEnvironment(base:baseEnv)
            for k in alwaysScrubbed {
                precondition(modeEnv[k] == nil && getenv(k) != nil, "\(mode) did not scrub \(k)")
            }
            precondition(modeEnv["LC_ALL"] == "en_US.UTF-8", "\(mode) lost LC_ALL")
            precondition(modeEnv["DISABLE_AUTOUPDATER"] == "1", "\(mode) lost DISABLE_AUTOUPDATER")
            if mode == .normal {
                precondition(modeEnv["JAVA_HOME"] == "/Library/Java/TestJDK", "normal mode dropped JAVA_HOME")
            } else {
                precondition(modeEnv["JAVA_HOME"] == nil, "\(mode) leaked JAVA_HOME")
            }
        }
        print("PASS all modes scrub TLS/injection/locale vars, keep LC_ALL and DISABLE_AUTOUPDATER, normal preserves JAVA_HOME")
        let original=try FilePolicy.load()
        precondition(original==FilePolicy())
        try policy.save(replacing:original)
        let loaded=try FilePolicy.load()
        precondition(loaded==policy)
        blocked{try original.save(replacing:original)}
        let check=try SandboxPlan(policy:policy,bin:bin,eligible:false,working:temp.path)
        try policy.commit(check)
        precondition(try! FilePolicy.load()==policy)
        let eligible=try SandboxPlan(policy:policy,bin:bin,eligible:true,working:temp.path)
        var expired=policy
        expired.folders[2].expires=Date().addingTimeInterval(-1)
        precondition((try! SandboxPlan(policy:expired,bin:bin,eligible:true,working:temp.path)).grants.count==2)
        let guardLock=NSLock()
        var wins=0
        DispatchQueue.concurrentPerform(iterations:10){_ in
            if (try? policy.commit(eligible)) != nil {
                guardLock.lock(); wins += 1; guardLock.unlock()
            }
        }
        guard (try FilePolicy.load()).folders.count==2,wins==1 else {print("FAIL one-time grant winners",wins);exit(8)}
        print("PASS 10 simultaneous claimants, exactly one grant. Expires and version check not consumed")
        let current=try FilePolicy.load()
        let unprotected=FilePolicy(mode:.normal,folders:grants)
        try unprotected.save(replacing:current)
        let off=try FilePolicy.load()
        let offPlan=try SandboxPlan(policy:off,bin:bin,eligible:true)
        precondition(offPlan.arguments.isEmpty && off.folders.count==2 && off.mode == .normal)
        try policy.save(replacing:off)
        _=NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let view=NSHostingView(rootView:AccessView{})
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:524,height:590),styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=view
        view.layoutSubtreeIfNeeded()
        window.setContentSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {exit(20)}
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:home+"/../access.png"))
        print("PASS normal mode and UI render",view.fittingSize)
        try fm.moveItem(at:input,to:input.deletingLastPathComponent().appendingPathComponent("moved"))
        try fm.createDirectory(at:input,withIntermediateDirectories:false)
        blocked{try policy.validate()}
        try Data("{broken".utf8).write(to:FilePolicy.file)
        blocked{_=try FilePolicy.load()}
        print("PASS replaced directory and corrupt file refused")
    }
}
