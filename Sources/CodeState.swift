import Foundation
import Darwin

// Public deployment details only. No prompts, argv, usernames, or credentials.
// CLAUDE_CONFIG_DIR is used only by the native CLI. Keep HOME, cwd and SDK pipes intact.
enum CodeProfile {
    static let name = "Code US Profile"
    static let url = codeProfile
    static let invalid = Issue("Code US Profile 不可用。请检查目录、权限或符号链接，未改用默认资料。")

    static func prepare() throws {
        try ensureStorage()
        guard mkdir(url.path,0o700) == 0 || errno == EEXIST else { throw invalid }
        _ = try identity()
    }
    // Check metadata only. Never load settings, account files or conversation content.
    static func identity() throws -> String {
        var parent = stat(), folder = stat()
        let uid = getuid()
        guard lstat(storage.path,&parent) == 0, parent.st_uid == uid,
              parent.st_mode & S_IFMT == S_IFDIR, parent.st_mode & 0o022 == 0,
              lstat(url.path,&folder) == 0, folder.st_uid == uid,
              folder.st_mode & S_IFMT == S_IFDIR, folder.st_mode & 0o777 == 0o700,
              access(url.path,R_OK|W_OK|X_OK) == 0 else { throw invalid }
        for name in [".claude.json",".credentials.json","settings.json","history.jsonl","projects","plugins","sessions","skills","agents","commands","CLAUDE.md"] {
            var item=stat()
            if lstat(url.appendingPathComponent(name).path,&item) == 0 {
                let kind=item.st_mode & S_IFMT
                guard item.st_uid == uid, kind == S_IFDIR || (kind == S_IFREG && item.st_nlink == 1) else {throw invalid}
            } else if errno != ENOENT {throw invalid}
        }
        return "us321-\(folder.st_dev)-\(folder.st_ino)"
    }
    static func matches(_ value:String?) -> Bool {
        guard let value, value.hasPrefix("/"), !value.contains("\0") else {return false}
        // A single canonical spelling also keeps macOS credential lookup consistent.
        return value == url.path
    }
    static func validateCaller() throws -> Bool {
        for key in ["ANTHROPIC_API_KEY","ANTHROPIC_AUTH_TOKEN","CLAUDE_CODE_OAUTH_TOKEN","CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR","CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR"] {
            if getenv(key) != nil { throw Issue("调用方传入了认证变量。请移除覆盖后再使用专用资料。") }
        }
        guard let supplied=getenv("CLAUDE_CONFIG_DIR") else {return false}
        guard matches(String(cString:supplied)) else {throw Issue("调用方指定了其他 Claude Code 资料目录，未启动。")}
        return true
    }
}

let codeState = storage.appendingPathComponent("CodeState", isDirectory:true)
let versions = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/claude/versions",isDirectory:true)
let codeVersionFile = storage.appendingPathComponent("CodeVersion")
let lastCodeCheck = codeState.appendingPathComponent("last.json")
let commandFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin",isDirectory:true)
let cliEntry = commandFolder.appendingPathComponent("claude")
let legacyIndependentEntry = commandFolder.appendingPathComponent("claude-us")
let legacyEntryMarker = storage.appendingPathComponent("IndependentCLI")
let originalBackupDir = storage.appendingPathComponent("OriginalCLI",isDirectory:true)
let originalMetaFile = originalBackupDir.appendingPathComponent("metadata.json")
let originalBinaryFile = originalBackupDir.appendingPathComponent("claude.original")
func validVersion(_ s:String) -> Bool {
    s.utf8.count < 40 && s.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#,options:.regularExpression) != nil
}
func selectedVersion() throws -> String {
    guard let raw = try? String(contentsOf:codeVersionFile,encoding:.utf8),
          validVersion(raw.trimmingCharacters(in:.whitespacesAndNewlines)) else {
        throw Issue("找不到已确认的 Claude Code 版本。")
    }
    return raw.trimmingCharacters(in:.whitespacesAndNewlines)
}
func newerVersion(_ version:String) -> String? {
    let items = (try? FileManager.default.contentsOfDirectory(atPath:versions.path)) ?? []
    return items.filter { validVersion($0) && $0.compare(version,options:.numeric) == .orderedDescending }
        .max { $0.compare($1,options:.numeric) == .orderedAscending }
}
struct CodeResult: Codable, Equatable {
    let at: Date
    let version: String
    let error: String?
    var attempts: Int? = nil
    var directoryID: String? = nil
    var callerSelectedProfile: Bool? = nil
    var fileMode:String? = nil
    var usedOnce:Bool? = nil
    static func read() -> Self? {
        guard let d = try? Data(contentsOf:lastCodeCheck) else { return nil }
        return try? JSONDecoder().decode(Self.self,from:d)
    }
    func save() throws {
        try JSONEncoder().encode(self).write(to:lastCodeCheck,options:.atomic)
    }
}
func processStamp(_ pid:pid_t) -> String? {
    var data = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid,PROC_PIDTBSDINFO,0,&data,size) == size, data.pbi_uid == getuid() else { return nil }
    return "\(pid)-\(data.pbi_start_tvsec)-\(data.pbi_start_tvusec)"
}
func ticket(_ pid:pid_t) -> URL {
    codeState.appendingPathComponent("session-\(pid)")
}
func purgeOldSessions() {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath:codeState.path) else { return }
    for name in names where name.hasPrefix("session-") {
        guard let pid = pid_t(name.dropFirst(8)), pid > 0, processStamp(pid) == nil, kill(pid,0) != 0, errno == ESRCH else { continue }
        try? FileManager.default.removeItem(at:ticket(pid))
    }
}
struct SessionList: Equatable {
    var managed: Set<String> = []
    var modes: Set<String> = []
    var other: Set<String> = []
    var scanFailed = false
    var active: Int { managed.count + other.count }
    var unverified: Int { other.count }
}

func codeSessions(_ version:String) -> SessionList {
    let profileID = try? CodeProfile.identity()
    // Look only at executable paths for this user. Do not inspect CLI arguments.
    // proc_pidpath returns physical paths (/private/tmp even when Foundation uses /tmp).
    let prefix: String
    if let bytes=realpath(versions.path,nil) {
        defer {free(bytes)}
        prefix=String(cString:bytes)+"/"
    } else {prefix=versions.path+"/"}
    var ids = [pid_t](repeating:0,count:2048)
    var n: Int32
    while true {
        let size = Int32(ids.count * MemoryLayout<pid_t>.size)
        n = proc_listpids(UInt32(PROC_UID_ONLY),getuid(),&ids,size)
        guard n > 0 else { return SessionList(scanFailed:true) }
        if n < size { break }
        guard ids.count < 65536 else { return SessionList(scanFailed:true) }
        ids += [pid_t](repeating:0,count:ids.count)
    }
    var result = SessionList()
    var buf = [CChar](repeating:0,count:4096)
    for pid in ids.prefix(Int(n)/MemoryLayout<pid_t>.size) where pid > 0 {
        guard proc_pidpath(pid,&buf,4096) > 0 else { continue }
        let path = String(cString:buf)
        guard path.hasPrefix(prefix) else { continue }
        let v = String(path.dropFirst(prefix.count))
        guard validVersion(v) else { continue }
        guard let stamp = processStamp(pid) else { result.scanFailed=true; continue }
        if let profileID, v == version, let text=try? String(contentsOf:ticket(pid),encoding:.utf8),
           let mode=FileMode.allCases.first(where:{text == profileID + ":" + stamp + ":" + $0.rawValue}) {
            result.modes.insert(mode.title)
            result.managed.insert(stamp)
        } else { result.other.insert(stamp) }
    }
    return result
}

func cliFileStamp(_ url:URL) throws -> String {
    let props = try FileManager.default.attributesOfItem(atPath:url.path)
    guard props[.type] as? FileAttributeType == .typeRegular,
          let node = props[.systemFileNumber] as? NSNumber,
          let date = props[.modificationDate] as? Date,
          FileManager.default.isExecutableFile(atPath:url.path) else {
        throw Issue("Claude Code 文件不存在或不可执行。")
    }
    return "\(node):\(date.timeIntervalSince1970)"
}
func verifyCLI(_ url: URL, until deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(16))) throws -> String {
    let original = try cliFileStamp(url)
    let exitCode = try CheckProcess.run("/usr/bin/codesign", ["--verify","--strict","-R",
        #"=anchor apple generic and identifier "com.anthropic.claude-code" and certificate leaf[subject.OU] = "Q6L2SF6YDW""#,url.path],
        until: deadline)
    guard exitCode == 0, try cliFileStamp(url) == original else { throw Issue("Claude Code 官方签名未通过或文件已变化。") }
    return original
}
