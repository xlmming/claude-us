import AppKit
import Foundation

// Decode only the active local provider's routing fields. Never store the settings file.
private struct Liming: Decodable {
    struct Provider: Decodable {
        struct Config: Decodable {
            let binaryPath: String?
            let homePath: String?
            let enabled: Bool?
            let limingRemoved: Bool?
        }
        let driver: String?
        let enabled: Bool?
        let config: Config?
    }
    let providerInstances: [String: Provider]?
    static var file: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lm/userdata/settings.json") }
    static func status(_ expected: URL) throws -> String {
        guard FileManager.default.fileExists(atPath:file.path) else { return "本地入口" }
        guard let data = try? Data(contentsOf:file), let settings = try? JSONDecoder().decode(Self.self,from:data)
        else { throw Issue("无法核对Liming Code 的入口设置。") }
        let claudeItems = (settings.providerInstances ?? [:]).filter { $0.key == "claudeAgent" || $0.value.driver == "claudeAgent" }.map(\.value)
        guard !claudeItems.isEmpty else { return "本地入口" }
        let active = claudeItems.filter { $0.enabled != false && $0.config?.enabled != false && $0.config?.limingRemoved != true }
        guard !active.isEmpty else { return "Liming Code 未启用" }
        let expectedDir = expected.deletingLastPathComponent().resolvingSymlinksInPath().path
        let legacyShadow = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/local/claude")
        var sawExplicitMatch = false
        var sawAutoMatch = false
        var sawExplicitBinary = false
        for item in active {
            guard item.driver == "claudeAgent" else {
                throw Issue("Liming Code 的 Claude 提供商设置异常，请核对设置。")
            }
            let rawBinary = item.config?.binaryPath?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            if rawBinary.isEmpty {
                // Liming Code resolves claudeAgent automatically via ['~/.claude/local/claude', '~/.local/bin/claude', ...].
                var shadowStat = stat()
                if lstat(legacyShadow.path, &shadowStat) == 0 {
                    throw Issue("发现旧版 ~/.claude/local/claude，Liming Code 会优先调用它。请先移除该旧文件。")
                }
                sawAutoMatch = true
            } else {
                guard rawBinary.hasPrefix("/"),
                      URL(fileURLWithPath:rawBinary).lastPathComponent == expected.lastPathComponent,
                      URL(fileURLWithPath:rawBinary).deletingLastPathComponent().resolvingSymlinksInPath().path == expectedDir else {
                    throw Issue("Liming Code 指定了其他 CLI 路径，请清空其二进制路径或指向 ~/.local/bin/claude。")
                }
                sawExplicitBinary = true
            }
            // A missing provider override is expected. The gate sets the profile
            // on exec. This check makes no claim about the host's own file reads.
            let home = item.config?.homePath?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            if !home.isEmpty {
                guard CodeProfile.matches(home) else {
                    throw Issue("Liming Code 指定了其他 Claude 资料目录，CLI 入口会拒绝冲突的目录。")
                }
                sawExplicitMatch = true
            }
        }
        let routeLabel = (sawAutoMatch && !sawExplicitBinary) ? "Liming Code 自动接入" : "Liming Code 入口一致"
        return routeLabel + (sawExplicitMatch ? " · 已指定相同目录" : " · 目录由入口指定")
    }
}

struct CLIState: Equatable {
    var selected: String?
    var sessions = SessionList()
    var error: String?
    var connection = ""
    var access:FilePolicy?
    var available = ""
    var record: CodeResult?
    var needsCheck: Bool { selected != nil || error != nil || sessions.active > 0 }
    var warning: String? {
        if sessions.unverified > 0 { return "发现 \(sessions.unverified) 个未经核验的原生进程，可能从其他版本或入口启动。" }
        if sessions.scanFailed { return "未能完整检查 CLI 进程。" }
        return error
    }
}

private struct FileMark: Equatable {
    let kind: FileAttributeType
    let inode: UInt64, length: UInt64
    let date: Date
    init?(_ u: URL) {
        guard let f = try? FileManager.default.attributesOfItem(atPath:u.path),
              let t = f[.type] as? FileAttributeType,
              (t == .typeRegular || t == .typeSymbolicLink),
              let number = f[.systemFileNumber] as? NSNumber, let size = f[.size] as? NSNumber,
              let last = f[.modificationDate] as? Date
        else { return nil }
        kind = t; inode = number.uint64Value; length = size.uint64Value; date = last
    }
}

final class CodeMonitor {
    private var knownFiles: [FileMark?] = []
    private var nextScan = Date.distantPast
    private var status = CLIState()
    private var installed = false
    private var lastDirectory: String?
    func read(force: Bool = false) -> CLIState {
        let fm = FileManager.default
        let version = try? selectedVersion()
        let binary = versions.appendingPathComponent(version ?? "missing")
        let entry = cliEntry
        let legacyShadow = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/local/claude")
        let files = [codeVersionFile,entry,binary,Liming.file,Install.helper,FilePolicy.file,legacyShadow].map { FileMark($0) }
        let configured = fm.fileExists(atPath:codeVersionFile.path)
        let directory = configured ? try? CodeProfile.identity() : nil
        if force || directory != lastDirectory || installed != configured || files != knownFiles || Date() >= nextScan || version != status.selected {
            nextScan = Date().addingTimeInterval(60)
            lastDirectory = directory
            installed = configured
            knownFiles = files
            status = CLIState(selected:version)
            if configured {
                do {
                    guard let version, files[1]?.kind == .typeRegular, files[2]?.kind == .typeRegular,
                          fm.isExecutableFile(atPath:entry.path), fm.isExecutableFile(atPath:binary.path)
                    else { throw Issue("CLI 入口或选定版本缺失，或已被替换。") }
                    guard directory != nil else {throw CodeProfile.invalid}
                    status.available = newerVersion(version) ?? ""
                    // Match the exact bundled gate, not just a file name or ad-hoc identifier.
                    guard fm.contentsEqual(atPath:Install.helper.path,andPath:entry.path) else {
                        throw Issue("CLI 入口与本版检查程序不一致，请核对后再使用。")
                    }
                    try Install.verifyHelper(entry)
                    status.connection = try Liming.status(entry)
                    let files=try FilePolicy.load()
                    if files.mode != .normal {
                        guard access(SandboxPlan.runner,X_OK)==0 else {throw SandboxPlan.unavailable}
                        try files.validate()
                    }
                    status.access=files
                } catch { status.error = (error as? Issue)?.message ?? "无法验证 CLI 入口。" }
            }
            purgeOldSessions()
        }
        status.access?.folders.removeAll{!$0.active(Date())}
        status.sessions = codeSessions(version ?? "")
        let record = configured ? CodeResult.read() : nil
        status.record = nil
        if let record {
            if directory != nil && record.directoryID == directory {
                status.record = record
            } else if record.directoryID == nil, record.error != nil {
                // Failure before identifying a profile: never display another
                // profile's details, but do not silently turn it into success.
                status.record = CodeResult(at:record.at, version:"", error:"启动前检查未通过，请查看调用方的错误提示。")
            }
        }
        return status
    }
}

func validateNative(_ v: String) async throws {
    _ = try CodeProfile.identity()
    let path = versions.appendingPathComponent(v)
    _ = try await CheckProcess.worker { try verifyCLI(path) }
    try Task.checkCancellation()
    guard try selectedVersion() == v else { throw Issue("CLI 版本变化，请重新检查。") }
}
