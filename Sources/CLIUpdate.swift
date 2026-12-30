import Foundation
import Darwin

enum CLIUpdate {
    struct Found: Sendable, Equatable {
        let version: String
        let staged: URL
        let stamp: String
        fileprivate let root: URL
        fileprivate let route: Int
    }

    enum Outcome: Sendable, Equatable {
        case upToDate(String)
        case newer(Found)
    }

    #if TESTING
    struct TestHooks {
        var installerCommand: ((String, URL) -> (path: String, args: [String]))? = nil
        var routeKey: (() -> Int)? = nil
        var checkPath: (() throws -> Void)? = nil
        var checkIP: ((Policy) async throws -> Void)? = nil
    }
    static var testHooks = TestHooks()
    #endif

    private static func currentRouteKey() -> Int {
        #if TESTING
        if let fn = testHooks.routeKey { return fn() }
        #endif
        return routeKey()
    }

    private static func checkNetworkPath() throws {
        #if TESTING
        if let fn = testHooks.checkPath { try fn(); return }
        #endif
        try checkPath()
    }

    private static func checkExitIP(_ policy: Policy) async throws {
        #if TESTING
        if let fn = testHooks.checkIP { try await fn(policy); return }
        #endif
        try await checkIP(policy)
    }

    private static func installerSpec(currentBin: URL, workspace: URL) -> (path: String, args: [String]) {
        #if TESTING
        if let fn = testHooks.installerCommand { return fn(currentBin.path, workspace) }
        #endif
        return (currentBin.path, ["install", "latest"])
    }

    static func sanitizeInstallerError(_ raw: String) -> String {
        var text = raw
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        if !homePath.isEmpty {
            text = text.replacingOccurrences(of: homePath, with: "[path]")
        }
        let user = NSUserName()
        if !user.isEmpty {
            text = text.replacingOccurrences(of: user, with: "[user]")
        }
        let patterns: [(String, String)] = [
            (#"(?<![0-9.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?![0-9.])"#, "[IP]"),
            (#"(?:~|(?<![:/])/(?:[A-Za-z0-9._-]+/)+)[A-Za-z0-9._-]*"#, "[path]"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
            }
        }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "" }
        let tail = lines.suffix(3).joined(separator: "\n")
        return tail.count > 300 ? String(tail.suffix(300)) : tail
    }

    static func check(progress: @Sendable (String) -> Void) async throws -> Outcome {
        try Task.checkCancellation()

        // 1. Preconditions
        guard Install.currentGateInstalled() else {
            throw Issue("请先接管默认 claude 命令并更新到本版保护入口，再检查 CLI 更新。")
        }
        let policy = try Policy.read()
        _ = try CodeProfile.identity()
        try Install.ensureNoActiveSessions()
        let cur = try selectedVersion()

        // 2. Exit verification
        try Task.checkCancellation()
        progress("正在核验出口…")
        let route = currentRouteKey()
        guard route != 0 else { throw Issue("网络设置暂时不可读，请重试。") }
        try checkNetworkPath()
        try await checkExitIP(policy)

        // 3. Verify current binary
        try Task.checkCancellation()
        let currentBin = versions.appendingPathComponent(cur)
        _ = try await CheckProcess.worker { try verifyCLI(currentBin) }

        // 4. Prepare isolated temporary workspace on the same volume as versions/
        try Task.checkCancellation()
        let fm = FileManager.default
        let tempRoot = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                  appropriateFor: versions, create: true)
        var keepWorkspace = false
        defer {
            if !keepWorkspace {
                try? fm.removeItem(at: tempRoot)
            }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempRoot.path)
        let tempHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let tempTmp = tempRoot.appendingPathComponent("tmp", isDirectory: true)
        let tempConfig = tempRoot.appendingPathComponent("config", isDirectory: true)
        for dir in [tempHome, tempTmp, tempConfig] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }

        // 5. Run official installer in isolated HOME
        try Task.checkCancellation()
        progress("正在下载官方 CLI…")
        let user = NSUserName().isEmpty ? "user" : NSUserName()
        let env = [
            "HOME=" + tempHome.path,
            "CFFIXED_USER_HOME=" + tempHome.path,
            "USER=" + user,
            "LOGNAME=" + user,
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR=" + tempTmp.path,
            "TZ=" + zone,
            "LANG=en_US.UTF-8",
            "LC_ALL=en_US.UTF-8",
            "CLAUDE_CONFIG_DIR=" + tempConfig.path,
        ]
        let spec = installerSpec(currentBin: currentBin, workspace: tempRoot)
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let exitCode = try await CheckProcess.worker {
            try CheckProcess.runInstaller(path: spec.path, args: spec.args, env: env,
                                          cwd: tempRoot.path, until: deadline)
        }
        guard exitCode == 0 else {
            let logURL = tempRoot.appendingPathComponent("installer.log")
            let raw = (try? Data(contentsOf: logURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let tail = sanitizeInstallerError(raw)
            let detail = tail.isEmpty ? "" : "\n" + tail
            throw Issue("官方 CLI 下载失败（退出码 \(exitCode)）。" + detail)
        }

        // 6. Re-verify exit and route stability
        try Task.checkCancellation()
        progress("正在复核出口与签名…")
        try checkNetworkPath()
        try await checkExitIP(policy)
        guard currentRouteKey() == route else {
            throw Issue("下载期间网络变化，已丢弃下载。")
        }
        guard try Policy.read() == policy, try selectedVersion() == cur else {
            throw Issue("下载期间配置变化，已丢弃下载。")
        }

        // 7. Identify downloaded version
        try Task.checkCancellation()
        let stagedVersionsDir = tempHome.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
        let entries = (try? fm.contentsOfDirectory(atPath: stagedVersionsDir.path)) ?? []
        let validEntries = entries.filter { name in
            guard validVersion(name) else { return false }
            let itemPath = stagedVersionsDir.appendingPathComponent(name).path
            var st = stat()
            guard lstat(itemPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
            return fm.isExecutableFile(atPath: itemPath)
        }
        guard let latest = validEntries.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            throw Issue("未在隔离目录中找到有效的官方 CLI 版本。")
        }
        if latest.compare(cur, options: .numeric) != .orderedDescending {
            return .upToDate(cur)
        }
        let stagedURL = stagedVersionsDir.appendingPathComponent(latest)
        let stamp = try await CheckProcess.worker { try verifyCLI(stagedURL) }
        keepWorkspace = true
        return .newer(Found(version: latest, staged: stagedURL, stamp: stamp, root: tempRoot, route: route))
    }

    static func apply(_ found: Found) async throws -> String {
        try Task.checkCancellation()
        guard validVersion(found.version) else {
            throw Issue("新版本号格式无效，已取消切换。")
        }
        guard Install.currentGateInstalled() else {
            throw Issue("保护入口状态已变化，请先在设置中核对。")
        }
        let policy = try Policy.read()
        _ = try CodeProfile.identity()
        try Install.ensureNoActiveSessions()

        let route = currentRouteKey()
        guard route != 0, route == found.route else {
            throw Issue("网络状态已变化，请重新检查 CLI 更新。")
        }
        try checkNetworkPath()
        try await checkExitIP(policy)
        guard currentRouteKey() == route else {
            throw Issue("切换期间网络发生变化，已取消。")
        }

        // Re-verify staged binary and stamp
        try await CheckProcess.worker {
            guard try cliFileStamp(found.staged) == found.stamp else {
                throw Issue("临时目录中的下载文件已变化，已取消切换。")
            }
            guard try verifyCLI(found.staged) == found.stamp else {
                throw Issue("下载文件的官方签名校验未通过，已取消切换。")
            }
        }

        try Task.checkCancellation()
        let dest = versions.appendingPathComponent(found.version)
        try await CheckProcess.worker {
            try Install.ensureNoActiveSessions()
            let fm = FileManager.default
            var st = stat()
            if lstat(dest.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFREG,
                      fm.contentsEqual(atPath: dest.path, andPath: found.staged.path) else {
                    throw Issue("版本 \(found.version) 已存在且内容不一致，已拒绝覆盖。")
                }
            } else if errno == ENOENT {
                let stagedAttrs = try fm.attributesOfItem(atPath: found.staged.path)
                let perms = (stagedAttrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o755
                let tempInVersions = versions.appendingPathComponent(".\(found.version).claudeus-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: tempInVersions) }
                try fm.copyItem(at: found.staged, to: tempInVersions)
                try fm.setAttributes([.posixPermissions: perms], ofItemAtPath: tempInVersions.path)
                _ = try verifyCLI(tempInVersions)
                if renamex_np(tempInVersions.path, dest.path, UInt32(RENAME_EXCL)) != 0 {
                    if errno == EEXIST {
                        throw Issue("版本 \(found.version) 已存在，已拒绝覆盖。")
                    }
                    throw Issue("无法将新版本放入 versions 目录，请检查权限。")
                }
            } else {
                throw Issue("无法检查目标版本目录状态。")
            }
            _ = try verifyCLI(dest)
            try Install.bind(found.version)
        }

        guard Install.currentGateInstalled(), (try? selectedVersion()) == found.version else {
            throw Issue("切换后保护入口状态核对未通过，请重新检查。")
        }
        discard(found)
        return found.version
    }

    static func discard(_ found: Found?) {
        guard let found else { return }
        try? FileManager.default.removeItem(at: found.root)
    }
}
