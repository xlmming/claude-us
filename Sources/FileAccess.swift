import Foundation
import Darwin

enum FileMode: String, Codable, CaseIterable {
    case normal, protected, strict
    var title:String {
        switch self {case .normal:return "普通";case .protected:return "文件保护";case .strict:return "严格"}
    }
}

func canonical(_ path:String) throws -> String {
    guard path.hasPrefix("/"), !path.contains("\0"), let p=realpath(path,nil) else {
        throw Issue("目录不存在或无法核对，请检查文件授权。")
    }
    defer {free(p)}
    return String(cString:p)
}
private func inside(_ path:String, _ base:String) -> Bool {
    let a=path.lowercased(), b=base.lowercased()
    return a==b || a.hasPrefix(b+"/")
}
private func forbidden(_ path:String,home:String) -> Bool {
    let system=["/System","/bin","/sbin","/Applications","/usr","/Library","/dev","/private/etc","/private/var/db"]
    if system.contains(where:{inside(path,$0)}) {return true}
    let project=home+"/.lm/projects"
    if inside(path,project) && path.lowercased() != project.lowercased() {return false}
    return ["Library",".ssh",".aws",".azure",".config",".gnupg",".kube",".local",".lm",".t3",".codex",".claude",
            ".claude.json",".gemini",".agents",".anthropic",".cursor",".docker",".gitconfig",".git-credentials",
            ".netrc",".npmrc","Desktop/Claude US.app","Applications/Claude US.app"].contains{inside(path,home+"/"+$0)}
}

struct FolderGrant: Identifiable, Codable, Equatable, Sendable {
    let id:UUID
    let path:String
    let device:Int32
    let inode:UInt64
    var write:Bool
    var expires:Date?
    var temporary:Bool {expires != nil}
    func active(_ now:Date) -> Bool { (expires ?? .distantFuture)>now }
    init(_ dir:URL,write:Bool=false,once:Bool=false) throws {
        let value=try canonical(dir.path)
        var info=stat()
        guard lstat(value,&info)==0, info.st_mode & S_IFMT == S_IFDIR else {throw Issue("请选择一个可用的文件夹。")}
        self.id=UUID();self.path=value;self.device=info.st_dev;self.inode=info.st_ino
        self.write=write;self.expires=once ? Date().addingTimeInterval(900) : nil
        try validate()
    }
    func validate() throws {
        let home=try canonical(FileManager.default.homeDirectoryForCurrentUser.path)
        var info=stat()
        guard path.utf8.count<4096, !path.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}),
              try canonical(path)==path, lstat(path,&info)==0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_dev==device,info.st_ino==inode else {throw Issue("授权目录已移动或被替换，请移除后重新选择。")}
        guard !["/","/Users","/Volumes","/Network","/private","/private/tmp","/private/var","/opt"].contains(path),
              !inside(home,path), !forbidden(path,home:home) else {
            throw Issue("不能授权系统、账号、密钥或整个用户目录。请选择具体项目文件夹。")
        }
    }
}

struct FilePolicy: Codable, Equatable {
    var mode:FileMode = .protected
    var folders:[FolderGrant] = []
    static let file=storage.appendingPathComponent("FileAccess.json")
    static let bad=Issue("文件保护设置无效或权限异常，已停止启动。请检查 FileAccess.json。")
    static let changed=Issue("文件授权发生变化，请重新打开设置或重新启动命令。")
    static func load() throws -> Self {
        var st=stat()
        if lstat(file.path,&st) != 0 {
            if errno == ENOENT {return Self()}
            throw bad
        }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_uid==getuid(), st.st_nlink==1, st.st_mode & 0o077==0,
              st.st_size>0, st.st_size<262144, let raw=try? Data(contentsOf:file),
              let value=try? JSONDecoder().decode(Self.self,from:raw), value.folders.count<=32,
              Set(value.folders.map(\.id)).count==value.folders.count else {throw bad}
        return value
    }
    func validate(_ now:Date=Date()) throws {
        guard folders.count<=32 else {throw Issue("最多可授权 32 个文件夹。")}
        for (i,folder) in folders.enumerated() where folder.active(now) {
            try folder.validate()
            if folders.prefix(i).contains(where:{$0.active(now) && (inside(folder.path,$0.path) || inside($0.path,folder.path))}) {
                throw Issue("授权目录不能重复或互相包含，请先移除重叠的授权。")
            }
        }
    }
    private static func locked<T>(_ action:() throws -> T) throws -> T {
        let fd=open(storage.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else {throw bad}
        defer {close(fd)}
        let until=DispatchTime.now().uptimeNanoseconds+300_000_000
        while flock(fd,LOCK_EX|LOCK_NB) != 0 {
            guard errno==EWOULDBLOCK, DispatchTime.now().uptimeNanoseconds<until else {throw changed}
            usleep(5_000)
        }
        defer {flock(fd,LOCK_UN)}
        return try action()
    }
    private func write() throws {
        let data=try JSONEncoder().encode(self)
        guard data.count<262144 else {throw Self.bad}
        let tmp=storage.appendingPathComponent(".policy-"+UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:tmp)}
        let fd=open(tmp.path,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else {throw Self.bad}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try handle.write(contentsOf:data)
        try handle.synchronize()
        try handle.close()
        guard rename(tmp.path,Self.file.path)==0 else {throw Self.bad}
    }
    func save(replacing old:Self) throws {
        try ensureStorage()
        try Self.locked {
            guard try Self.load()==old else {throw Self.changed}
            var result=self
            result.folders.removeAll{ !$0.active(Date()) || ($0.temporary && result.mode == .normal) }
            if result.mode != .normal {try result.validate()}
            try result.write()
        }
    }
    // Serialize the final check with edits. One-shot grants cannot be reused by parallel launches.
    @discardableResult
    func commit(_ plan:SandboxPlan, until deadline:ContinuousClock.Instant? = nil) throws -> Self {
        try Self.locked {
            if let deadline { try CheckProcess.check(deadline) }
            guard try Self.load()==self else {throw Self.changed}
            if mode != .normal {
                let now=Date()
                for grant in plan.grants {
                    guard grant.active(now) else {throw Self.changed}
                    try grant.validate()
                }
                if let one=plan.grants.first(where:{$0.temporary}) {
                    var updated=self
                    updated.folders.removeAll{$0.id==one.id || !$0.active(now)}
                    if let deadline { try CheckProcess.check(deadline) }
                    try updated.write()
                    return updated
                }
            }
            return self
        }
    }
}

struct SandboxPlan: Sendable {
    static let runner="/usr/bin/sandbox-exec"
    private static let allowedEnv:Set<String> = [
        "HOME","USER","LOGNAME","SHELL","PWD",
        "COLORTERM","NO_COLOR","FORCE_COLOR","COLUMNS","LINES",
        "__CF_USER_TEXT_ENCODING","SECURITYSESSIONID",
        "CLAUDE_CODE_ENTRYPOINT",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC",
        "CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING",
        "CLAUDE_CODE_MAX_OUTPUT_TOKENS",
        "CLAUDE_CODE_DISABLE_TERMINAL_TITLE",
        "DISABLE_AUTOUPDATER","DISABLE_TELEMETRY",
        "DISABLE_ERROR_REPORTING","DISABLE_COST_WARNINGS",
        "T3_ACP_MCP_NODE","T3_ACP_MCP_ENTRYPOINT",
        "T3_ACP_MCP_ENDPOINT","T3_ACP_MCP_AUTHORIZATION"
    ]
    private static let hostFingerprintPrefixes = [
        "CURSOR_","VSCODE_","ANTIGRAVITY","WINDSURF",
        "ITERM_","KITTY_","ALACRITTY_","GHOSTTY_","WEZTERM_"
    ]
    private static let hostFingerprintExact:Set<String> = [
        "__CFBundleIdentifier","XPC_SERVICE_NAME","XPC_FLAGS",
        "TERM_PROGRAM","TERM_PROGRAM_VERSION","TERMINAL_EMULATOR","WT_SESSION"
    ]
    private static let scrubAlwaysExact:Set<String> = [
        "NODE_OPTIONS","NODE_EXTRA_CA_CERTS","NODE_TLS_REJECT_UNAUTHORIZED",
        "SSL_CERT_FILE","SSL_CERT_DIR","LANGUAGE"
    ]
    private static func shouldScrubAlways(_ key:String) -> Bool {
        scrubAlwaysExact.contains(key) || key.hasPrefix("DYLD_") || (key.hasPrefix("LC_") && key != "LC_ALL")
    }
    let mode:FileMode
    let grants:[FolderGrant]
    let arguments:[String]
    let scratch:String
    let allowOpen:Bool
    static let unavailable=Issue("文件沙盒校验失败，未启动 Claude Code。请检查系统兼容性和文件授权。")
    init(policy:FilePolicy,bin:URL,eligible:Bool,allowOpen:Bool=false,working:String=FileManager.default.currentDirectoryPath) throws {
        mode=policy.mode
        self.allowOpen=allowOpen
        if mode == .normal {grants=[];arguments=[];scratch="";return}
        guard access(Self.runner,X_OK)==0 else {throw Self.unavailable}
        let now=Date()
        try policy.validate(now)
        let home=try canonical(FileManager.default.homeDirectoryForCurrentUser.path)
        let cwd=try canonical(working)
        let data=try canonical(CodeProfile.url.path)
        let native=try canonical(bin.path)
        grants=policy.folders.filter{ $0.active(now) && (!$0.temporary || (eligible && (cwd==$0.path || cwd.hasPrefix($0.path+"/")))) }
        let tmp=data+"/SandboxTemp"
        var st=stat()
        guard mkdir(tmp,0o700)==0 || errno==EEXIST, lstat(tmp,&st)==0, st.st_mode & S_IFMT==S_IFDIR,
              st.st_uid==getuid(), st.st_mode & 0o777==0o700 else {throw Self.unavailable}
        scratch=tmp
        // Use named sandbox parameters. No folder name is interpolated into Scheme code.
        var params:[String]=[]
        func parameter(_ value:String)->String {
            let name="P\(params.count/2)"
            params += ["-D",name+"="+value]
            return "(param \""+name+"\")"
        }
        func subtree(_ path:String)->String {"(subpath "+parameter(path)+")"}
        func exact(_ path:String)->String {"(literal "+parameter(path)+")"}
        var rules=["(version 1)","(allow default)"]
        rules.append(#"(deny appleevent-send (with no-log))"#)
        rules.append(#"(deny process-exec (literal "/bin/launchctl") (with no-log))"#)
        if !allowOpen {
            rules.append(#"(deny process-exec (literal "/usr/bin/open") (with no-log))"#)
        }
        if mode == .strict {
            rules += [#"(deny file-read* file-write* (subpath "/") (with no-log))"#,
                      #"(allow file-read* (literal "/") (literal "/tmp") (literal "/etc") (literal "/var") (subpath "/System/Library") (subpath "/bin") (subpath "/sbin") (subpath "/usr") (subpath "/Library/Apple") (subpath "/Library/Developer") (subpath "/Library/Keychains") (subpath "/Library/Preferences") (subpath "/private/etc") (subpath "/private/var/db/timezone") (subpath "/private/var/db/mds") (subpath "/private/var/select") (subpath "/opt/homebrew"))"#,
                      #"(allow file-read* file-write* (subpath "/dev"))"#]
        } else {
            for path in ["/Users","/Volumes","/Network","/System/Volumes/Data","/private/tmp","/private/var/folders",home] {
                rules.append("(deny file-read* file-write* "+subtree(path)+" (with no-log))")
            }
            // getcwd on Darwin needs both operations on the directory itself, never its descendants.
            if !forbidden(cwd,home:home) {
                rules.append("(allow file-read-data file-read-metadata "+exact(cwd)+")")
            }
        }
        // Interactive Claude Code hardcodes /tmp/claude-<uid> and /tmp/claude-tool-results ignoring TMPDIR.
        // Allow only those dedicated paths while keeping /private/tmp listing and other temp files blocked.
        rules.append(#"(allow file-read-metadata (literal "/tmp") (literal "/private") (literal "/private/tmp"))"#)
        rules.append("(allow file-read* file-write* "+subtree("/private/tmp/claude-\(getuid())")+")")
        rules.append("(allow file-read* file-write* "+subtree("/private/tmp/claude-tool-results")+")")
        rules.append("(allow file-read* file-map-executable "+exact(native)+")")
        rules.append("(allow file-read* file-write* "+subtree(data)+")")
        rules.append("(allow file-read* file-write* "+subtree(home+"/Library/Keychains")+")")
        rules.append("(allow file-read* "+exact(home+"/Library/Preferences/com.apple.security.plist")+")")
        for grant in grants {
            let expr=subtree(grant.path)
            rules.append("(allow file-read* "+expr+")")
            rules.append(grant.write ? "(allow file-write* "+expr+")" : "(deny file-write* "+expr+" (with no-log))")
            rules.append("(deny file-write-unlink "+exact(grant.path)+" (with no-log))")
        }
        for path in [home+"/Desktop/Claude US.app",home+"/Applications/Claude US.app",home+"/.local/bin",home+"/.local/share/claude/versions",data] {
            rules.append("(deny file-write* "+exact(path)+" (with no-log))")
        }
        rules.append("(deny file-write* "+subtree(home+"/Desktop/Claude US.app")+" (with no-log))")
        rules.append("(deny file-write* "+subtree(home+"/Applications/Claude US.app")+" (with no-log))")
        rules.append("(deny file-write* "+subtree("/Applications")+" (with no-log))")
        self.arguments=params+["-p",rules.joined(separator:"\n")]
    }

    // Verify a protected, non-secret sentinel and the selected CLI before recording success.
    func preflight(_ bin:URL, until deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(8))) throws {
        try CheckProcess.check(deadline)
        if mode == .normal { return }
        // Run leaf commands directly so cancellation cannot leave shell children behind.
        let read = arguments + ["/usr/bin/head", "-c", "1"]
        guard try CheckProcess.run(Self.runner, read+[bin.path], until:deadline) == 0,
              try CheckProcess.run(Self.runner, read+[codeVersionFile.path], until:deadline) != 0
        else { throw Self.unavailable }
    }
    // Build an explicit envp without changing the environment of the Swift
    // runtime, the network session, or any other threads in this process.
    func childEnvironment(base:[String:String] = [:]) throws -> [String:String] {
        let inherited = ProcessInfo.processInfo.environment
        var result = inherited
        let rawTerm = inherited["TERM"]
        let cleanTerm:String? = {
            guard let t = rawTerm, !t.isEmpty else { return nil }
            return ["dumb","xterm","xterm-256color","screen-256color","tmux-256color"].contains(t) ? t : "xterm-256color"
        }()
        let rawPath = inherited["PATH"] ?? ""
        var seenPath = Set<String>()
        let cleanSegments = rawPath.split(separator:":").map(String.init).filter { seg in
            seg.hasPrefix("/") && !seg.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) && seenPath.insert(seg).inserted
        }
        let cleanPath = cleanSegments.isEmpty ? "/usr/bin:/bin:/usr/sbin:/sbin" : cleanSegments.joined(separator:":")
        let validCFHome:String? = {
            guard let cf = inherited["CFFIXED_USER_HOME"],
                  let h = inherited["HOME"],
                  let c1 = try? canonical(cf), let c2 = try? canonical(h), c1 == c2 else { return nil }
            return cf
        }()
        if mode == .normal {
            for key in inherited.keys where Self.hostFingerprintExact.contains(key) ||
                Self.hostFingerprintPrefixes.contains(where:{ key.uppercased().hasPrefix($0) }) {
                result.removeValue(forKey:key)
            }
        } else {
            result = inherited.filter { Self.allowedEnv.contains($0.key) }
            result["CFFIXED_USER_HOME"] = validCFHome
            for key in ["TMPDIR","TMP","TEMP"] { result[key] = scratch }
        }
        result["PATH"] = cleanPath
        result["TERM"] = cleanTerm
        for key in Array(result.keys) where Self.shouldScrubAlways(key) {
            result.removeValue(forKey:key)
        }
        for (k,v) in base { result[k] = v }
        guard result.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.contains("\0") && !$0.value.contains("\0") }) else {
            throw Self.unavailable
        }
        return result
    }

    func replace(with bin:URL, environment:[String:String], until deadline:ContinuousClock.Instant) throws -> Never {
        let prefix=mode == .normal ? [cliEntry.path] : [Self.runner]+arguments+[bin.path]
        let allocated=prefix.map { strdup($0) }
        let entries=environment.map { strdup($0.key+"="+$0.value) }
        defer {
            for p in allocated { free(p) }
            for p in entries { free(p) }
        }
        guard !allocated.contains(where:{$0 == nil}), !entries.contains(where:{$0 == nil}) else { throw Self.unavailable }
        var argv=allocated
        for i in 1..<Int(CommandLine.argc) {argv.append(CommandLine.unsafeArgv[i])}
        argv.append(nil)
        var envp=entries+[nil]
        try CheckProcess.check(deadline)
        _ = execve(mode == .normal ? bin.path : Self.runner,&argv,&envp)
        throw Issue("系统无法启动 Claude Code，未跳过文件保护。")
    }
}
