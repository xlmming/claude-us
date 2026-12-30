import AppKit
import Foundation
import Darwin
import Security

struct OriginalCLIBackup: Codable, Equatable {
    enum Kind: String, Codable { case absent, symlink, file }
    let kind: Kind
    var linkTarget: String? = nil
    var permissions: Int? = nil
}

enum Install {
    static var candidates:[String] {
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(atPath:versions.path)) ?? [])
            .filter { validVersion($0) && fm.isExecutableFile(atPath:versions.appendingPathComponent($0).path) }
            .sorted { $0.compare($1,options:.numeric) == .orderedDescending }
    }
    static var helper:URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/claude-us")
    }
    static func verifyHelper(_ url:URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              FileManager.default.isExecutableFile(atPath:url.path) else {
            throw Issue("安装包中的命令行组件缺失，请重新安装。")
        }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue:kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(#"identifier "local.claudeus.gate""# as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else { throw Issue("命令行组件校验失败。") }
    }
    static func isHelper(_ url:URL) -> Bool {
        (try? verifyHelper(url)) != nil
    }
    static func configured() -> Bool {
        (try? selectedVersion()) != nil && isHelper(cliEntry)
    }
    static func currentGateInstalled() -> Bool {
        configured() && FileManager.default.contentsEqual(atPath:helper.path,andPath:cliEntry.path)
    }
    static func validateChoice(_ version:String) throws {
        guard validVersion(version), candidates.contains(version) else {throw Issue("没有找到选定的 Claude Code 版本。")}
        _ = try verifyCLI(versions.appendingPathComponent(version))
        try verifyHelper(helper)
    }
    static func ensureNoActiveSessions() throws {
        for v in Set(candidates + [(try? selectedVersion()) ?? ""]).filter({ !$0.isEmpty }) {
            let s = codeSessions(v)
            if s.active > 0 || s.scanFailed {
                throw Issue("请先结束正在运行的 Claude Code 会话，再替换或还原命令。")
            }
        }
    }
    private static func prepareBackupDir() throws {
        try ensureStorage()
        try FileManager.default.createDirectory(at:originalBackupDir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var st = stat()
        guard lstat(originalBackupDir.path,&st) == 0, st.st_uid == getuid(),
              (st.st_mode & S_IFMT) == S_IFDIR else {
            throw Issue("备份目录异常，请检查设置目录。")
        }
    }
    private static func saveBackupMeta(_ meta:OriginalCLIBackup) throws {
        try prepareBackupDir()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try storePrivate(encoder.encode(meta), to: originalMetaFile)
    }
    private static let backupInvalid = Issue("原命令备份不完整或信息损坏。已保留现有入口和备份，请先核对 OriginalCLI 目录。")

    // Nil means a legacy install with no backup directory at all. Never treat a
    // malformed, incomplete or unexpected backup as a missing legacy backup.
    private static func loadBackup() throws -> OriginalCLIBackup? {
        var dir = stat()
        guard lstat(originalBackupDir.path,&dir) == 0 else {
            if errno == ENOENT { return nil }
            throw backupInvalid
        }
        guard dir.st_mode & S_IFMT == S_IFDIR, dir.st_uid == getuid(), dir.st_mode & 0o022 == 0 else { throw backupInvalid }
        var meta = stat()
        guard lstat(originalMetaFile.path,&meta) == 0, meta.st_mode & S_IFMT == S_IFREG,
              meta.st_uid == getuid(), meta.st_nlink == 1, meta.st_mode & 0o022 == 0,
              meta.st_size > 0, meta.st_size <= 65536,
              let data = try? Data(contentsOf:originalMetaFile),
              let saved = try? JSONDecoder().decode(OriginalCLIBackup.self,from:data)
        else { throw backupInvalid }
        var file = stat()
        let exists = lstat(originalBinaryFile.path,&file) == 0
        guard exists || errno == ENOENT else { throw backupInvalid }
        switch saved.kind {
        case .file:
            guard exists, file.st_mode & S_IFMT == S_IFREG, file.st_uid == getuid(), file.st_nlink == 1,
                  file.st_mode & 0o022 == 0, let perms=saved.permissions, (0...0o777).contains(perms),
                  saved.linkTarget == nil else { throw backupInvalid }
        case .symlink:
            guard !exists, saved.permissions == nil, let target=saved.linkTarget, !target.isEmpty,
                  !target.contains("\0") else { throw backupInvalid }
        case .absent:
            guard !exists, saved.linkTarget == nil, saved.permissions == nil else { throw backupInvalid }
        }
        return saved
    }

    private static func finishRestore(_ saved: OriginalCLIBackup?) throws {
        // Remove only known, verified backup items. Preserve unrelated files.
        guard try loadBackup() == saved else { throw backupInvalid }
        if let saved {
            switch saved.kind {
            case .file:
                var st=stat()
                guard lstat(cliEntry.path,&st)==0, st.st_mode & S_IFMT == S_IFREG,
                      Int(st.st_mode & 0o777) == saved.permissions,
                      FileManager.default.contentsEqual(atPath:cliEntry.path,andPath:originalBinaryFile.path)
                else { throw Issue("还原后的文件核对失败，已保留备份。") }
            case .symlink:
                guard try FileManager.default.destinationOfSymbolicLink(atPath:cliEntry.path) == saved.linkTarget
                else { throw Issue("还原后的链接核对失败，已保留备份。") }
            case .absent: break
            }
        }
        guard unlink(codeVersionFile.path) == 0 || errno == ENOENT else {
            throw Issue("入口已还原，但未能清除版本记录。已保留备份。")
        }
        if let saved {
            if saved.kind == .file && unlink(originalBinaryFile.path) != 0 {
                throw Issue("入口已还原，原文件备份未能清理。")
            }
            guard unlink(originalMetaFile.path) == 0 else { throw Issue("入口已还原，备份信息未能清理。") }
            _ = rmdir(originalBackupDir.path)
        }
        cleanupLegacyIndependentEntry()
    }

    private static func backupOriginalIfNeeded() throws {
        let fm = FileManager.default
        let prior = try loadBackup()
        var st = stat()
        if lstat(cliEntry.path, &st) != 0 {
            guard errno == ENOENT else { throw Issue("无法读取 ~/.local/bin/claude 状态。") }
            if prior == nil {
                try saveBackupMeta(OriginalCLIBackup(kind: .absent))
            }
            return
        }
        guard st.st_uid == getuid() else {
            throw Issue("~/.local/bin/claude 不属于当前用户，未覆盖。")
        }
        let kind = st.st_mode & S_IFMT
        if kind == S_IFREG && isHelper(cliEntry) {
            return
        }
        if let prior {
            // A previous bind may have stopped after making its backup.
            if kind == S_IFLNK, prior.kind == .symlink {
                let dest = try fm.destinationOfSymbolicLink(atPath:cliEntry.path)
                if dest == prior.linkTarget { return }
                if !dest.isEmpty, !dest.contains("\0"),
                   let versionsReal = try? canonical(versions.path),
                   let priorTarget = prior.linkTarget,
                   let commandReal = try? canonical(commandFolder.path) {
                    let priorURL = priorTarget.hasPrefix("/")
                        ? URL(fileURLWithPath: priorTarget)
                        : URL(fileURLWithPath: priorTarget, relativeTo: URL(fileURLWithPath: commandReal))
                    let priorStd = priorURL.standardizedFileURL
                    let priorResolved: String? = (try? canonical(priorStd.path)) ?? {
                        guard let parentReal = try? canonical(priorStd.deletingLastPathComponent().path) else { return nil }
                        let leaf = priorStd.lastPathComponent
                        guard !leaf.isEmpty, leaf != ".", leaf != ".." else { return nil }
                        return parentReal + "/" + leaf
                    }()
                    let prefix = versionsReal + "/"
                    if let priorResolved, priorResolved.hasPrefix(prefix),
                       let newReal = try? canonical(cliEntry.path), newReal.hasPrefix(prefix) {
                        let newVer = String(newReal.dropFirst(prefix.count))
                        if !newVer.contains("/"), validVersion(newVer),
                           (try? verifyCLI(URL(fileURLWithPath: newReal))) != nil {
                            try saveBackupMeta(OriginalCLIBackup(kind: .symlink, linkTarget: dest))
                            return
                        }
                    }
                }
            }
            if kind == S_IFREG, prior.kind == .file,
               Int(st.st_mode & 0o777) == prior.permissions,
               fm.contentsEqual(atPath:cliEntry.path,andPath:originalBinaryFile.path) { return }
            throw Issue("已有不同的原命令备份，已停止替换。请先核对 OriginalCLI 目录。")
        }
        if kind == S_IFLNK {
            let dest = try fm.destinationOfSymbolicLink(atPath: cliEntry.path)
            guard !dest.isEmpty, !dest.contains("\0") else {
                throw Issue("原有的 ~/.local/bin/claude 符号链接无效，请先核对。")
            }
            try saveBackupMeta(OriginalCLIBackup(kind: .symlink, linkTarget: dest))
        } else if kind == S_IFREG {
            try prepareBackupDir()
            let staged = originalBackupDir.appendingPathComponent(".orig-" + UUID().uuidString)
            defer { try? fm.removeItem(at: staged) }
            try fm.copyItem(at: cliEntry, to: staged)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            guard rename(staged.path, originalBinaryFile.path) == 0 else {
                throw Issue("无法备份原有的 ~/.local/bin/claude。")
            }
            let perms = Int(st.st_mode & 0o777)
            try saveBackupMeta(OriginalCLIBackup(kind: .file, permissions: perms))
        } else {
            throw Issue("~/.local/bin/claude 不是普通文件或符号链接，未覆盖。")
        }
    }
    private static func cleanupLegacyIndependentEntry() {
        try? FileManager.default.removeItem(at: legacyEntryMarker)
        if isHelper(legacyIndependentEntry) {
            try? FileManager.default.removeItem(at: legacyIndependentEntry)
        }
    }
    static func bind(_ version:String) throws {
        guard (try? Policy.read()) != nil else {throw Issue("请先核对并保存出口 IPv4。")}
        try validateChoice(version)
        let fm = FileManager.default
        try ensureStorage()
        let active = try? selectedVersion()
        let needGateReplace = !isHelper(cliEntry) || !fm.contentsEqual(atPath:helper.path,andPath:cliEntry.path)
        if needGateReplace || (active != nil && active != version) {
            try ensureNoActiveSessions()
        }
        try CodeProfile.prepare()
        try fm.createDirectory(at:codeState,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard (try codeState.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw Issue("请检查命令行状态目录。")
        }
        try fm.createDirectory(at:commandFolder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o755])
        guard (try commandFolder.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw Issue("~/.local/bin 不能是符号链接，请先核对目录。")
        }
        try backupOriginalIfNeeded()
        if needGateReplace {
            let staged = commandFolder.appendingPathComponent(".claude-us-gate-" + UUID().uuidString)
            defer { try? fm.removeItem(at:staged) }
            try fm.copyItem(at:helper,to:staged)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:staged.path)
            try verifyHelper(staged)
            guard rename(staged.path,cliEntry.path) == 0 else {
                throw Issue("无法替换 ~/.local/bin/claude，请检查目录权限。")
            }
        }
        try verifyHelper(cliEntry)
        try storePrivate(Data((version+"\n").utf8),to:codeVersionFile)
        cleanupLegacyIndependentEntry()
    }
    @discardableResult
    static func restore() throws -> String {
        let fm = FileManager.default
        try ensureNoActiveSessions()
        var st = stat()
        if lstat(cliEntry.path, &st) == 0 {
            guard st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFREG, isHelper(cliEntry) else {
                throw Issue("当前 ~/.local/bin/claude 已不是保护入口，无需还原。")
            }
        } else if errno != ENOENT {
            throw Issue("无法读取 ~/.local/bin/claude 状态。")
        }
        try fm.createDirectory(at:commandFolder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o755])
        guard (try commandFolder.resourceValues(forKeys:[.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw Issue("~/.local/bin 不能是符号链接，请先核对目录。")
        }
        let backup = try loadBackup()
        let staged = commandFolder.appendingPathComponent(".claude-us-restore-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staged) }
        let summary: String
        if let backup, backup.kind == .file {
            var bst = stat()
            guard lstat(originalBinaryFile.path, &bst) == 0, bst.st_uid == getuid(),
                  (bst.st_mode & S_IFMT) == S_IFREG, !isHelper(originalBinaryFile) else {
                throw Issue("原版备份文件缺失或异常，未修改当前入口。")
            }
            try fm.copyItem(at: originalBinaryFile, to: staged)
            guard let mode = backup.permissions else { throw backupInvalid }
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: staged.path)
            guard fm.contentsEqual(atPath:staged.path,andPath:originalBinaryFile.path) else { throw backupInvalid }
            guard rename(staged.path, cliEntry.path) == 0 else {
                throw Issue("无法将备份文件还原到 ~/.local/bin/claude。")
            }
            summary = "已还原原有的 ~/.local/bin/claude。"
        } else {
            var linkDest: String?
            if let backup, backup.kind == .symlink, let target = backup.linkTarget, !target.isEmpty, !target.contains("\0") {
                let resolved = target.hasPrefix("/") ? URL(fileURLWithPath: target) : commandFolder.appendingPathComponent(target)
                guard fm.fileExists(atPath:resolved.path) else {
                    throw Issue("原版符号链接的目标已不存在，已保留当前入口和备份。")
                }
                linkDest = target
            }
            if linkDest == nil {
                let preferred = (try? selectedVersion()).flatMap { candidates.contains($0) ? $0 : nil } ?? candidates.first
                if let ver = preferred {
                    let official = versions.appendingPathComponent(ver)
                    _ = try verifyCLI(official)
                    linkDest = official.path
                } else if backup?.kind == .absent {
                    if fm.fileExists(atPath: cliEntry.path) {
                        try fm.removeItem(at: cliEntry)
                    }
                    try finishRestore(backup)
                    return "已移除保护入口。"
                } else {
                    throw Issue("未找到可还原的官方 Claude Code 版本。")
                }
            }
            guard let dest = linkDest, symlink(dest, staged.path) == 0 else {
                throw Issue("无法创建官方原版符号链接。")
            }
            guard rename(staged.path, cliEntry.path) == 0 else {
                throw Issue("无法还原 ~/.local/bin/claude。")
            }
            guard try fm.destinationOfSymbolicLink(atPath:cliEntry.path) == dest else {
                throw Issue("还原后的链接核对失败，已保留备份。")
            }
            summary = "已还原 ~/.local/bin/claude 的命令链接。"
        }
        try finishRestore(backup)
        return summary
    }
    static func commit(ip:String, previous:Policy?) async throws {
        guard isIPv4(ip) else { throw Issue("请输入准确的 IPv4 地址，如 192.0.2.1。") }
        let candidate=Policy(expectedIPv4:ip,approvedBuild:previous?.approvedBuild ?? "unreviewed")
        let path = routeKey()
        try await checkIP(candidate)
        try Task.checkCancellation()
        guard path == routeKey(), (try? Policy.read()) == previous else { throw Issue("检查期间网络或设置有变化，请重新核对。") }
        if previous == nil && FileManager.default.fileExists(atPath:Policy.file.path) {
            throw Issue("已有设置文件无法读取。请先备份或修复 LauncherPolicy.json。")
        }
        if previous != candidate { try candidate.save() }
    }
}
