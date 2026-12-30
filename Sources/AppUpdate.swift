import AppKit
import CryptoKit
import Darwin
import Foundation

enum AppUpdate {
    struct ReleaseInfo: Sendable, Equatable {
        let tagName: String
        let version: String
        let publishedAt: String
        let notes: String
        let htmlURL: URL
        let dmgName: String
        let dmgURL: URL
        let dmgSize: Int64
        let checksumsURL: URL
    }

    struct ProgressUpdate: Sendable, Equatable {
        let step: String
        let fraction: Double?
        let detail: String
    }

    struct StagedApp: Sendable, Equatable {
        let release: ReleaseInfo
        let dmgPath: URL
        let expectedSHA256: String
        let verifiedAppPath: URL
        let verifiedBuild: String
        let root: URL
    }

    enum CheckResult: Sendable, Equatable {
        case upToDate(current: String, latest: ReleaseInfo?)
        case available(ReleaseInfo)
    }

    struct InstallOutcome: Sendable, Equatable {
        let version: String
        let gateSynced: Bool
        let gatePendingReason: String?
    }

    #if TESTING
    struct TestHooks {
        var currentVersion: (() -> String)? = nil
        var fetchRelease: (() async throws -> (Int, Data))? = nil
        var downloadFile: ((URL, URL, @escaping @Sendable (Int64, Int64) -> Void) async throws -> Void)? = nil
    }
    static var testHooks = TestHooks()
    #endif

    static func currentVersion() -> String {
        #if TESTING
        if let fn = testHooks.currentVersion { return fn() }
        #endif
        return appVersion
    }

    static var currentBuild: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
    }

    static func normalizeVersion(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        guard s.utf8.count < 32,
              s.range(of: #"^[0-9]+(\.[0-9]+){1,3}$"#, options: .regularExpression) != nil else {
            return nil
        }
        let parts = s.split(separator: ".").map(String.init)
        guard parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return s
    }

    static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.split(separator: ".").compactMap { Int($0) }
        let b = rhs.split(separator: ".").compactMap { Int($0) }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    static func isAllowedGitHubURL(_ url: URL, apiOnly: Bool = false) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else {
            return false
        }
        if apiOnly {
            return host == "api.github.com"
        }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    private final class StreamDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let destination: URL
        private let maxBytes: Int64
        private let expectedFallback: Int64
        private let onProgress: @Sendable (Int64, Int64) -> Void
        private var continuation: CheckedContinuation<Void, Error>?
        private var finished = false
        private var moveError: Error?

        init(destination: URL, maxBytes: Int64, expectedFallback: Int64,
             onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
            self.destination = destination
            self.maxBytes = maxBytes
            self.expectedFallback = expectedFallback
            self.onProgress = onProgress
        }

        func attach(_ continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            self.continuation = continuation
            lock.unlock()
        }

        private func finish(_ result: Result<Void, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, AppUpdate.isAllowedGitHubURL(url) else {
                completionHandler(nil)
                task.cancel()
                finish(.failure(Issue("下载重定向指向了非 GitHub 安全地址，已中止。")))
                return
            }
            var clean = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: request.timeoutInterval)
            clean.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
            clean.setValue("ClaudeUSLauncher/" + appVersion, forHTTPHeaderField: "User-Agent")
            completionHandler(clean)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > maxBytes || (totalBytesExpectedToWrite > 0 && totalBytesExpectedToWrite > maxBytes) {
                downloadTask.cancel()
                finish(.failure(Issue("下载文件超过允许大小限制，已中止。")))
                return
            }
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedFallback
            onProgress(totalBytesWritten, expected)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard let http = downloadTask.response as? HTTPURLResponse,
                  let url = http.url, AppUpdate.isAllowedGitHubURL(url),
                  http.statusCode == 200 else {
                moveError = Issue("GitHub 下载响应异常，请稍后重试。")
                return
            }
            do {
                let fm = FileManager.default
                let attrs = try fm.attributesOfItem(atPath: location.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                guard size > 0, size <= maxBytes else {
                    moveError = Issue("下载文件大小异常，已中止。")
                    return
                }
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.moveItem(at: location, to: destination)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            } catch {
                moveError = Issue("保存下载文件失败，请检查磁盘空间后重试。")
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let moveError {
                finish(.failure(moveError))
                return
            }
            if let error {
                if (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled {
                    finish(.failure(CancellationError()))
                } else {
                    finish(.failure(Issue("下载失败，请检查网络后重试。")))
                }
                return
            }
            guard FileManager.default.fileExists(atPath: destination.path) else {
                finish(.failure(Issue("下载未生成有效文件，请重试。")))
                return
            }
            finish(.success(()))
        }
    }

    private struct GitHubReleaseDTO: Decodable {
        struct AssetDTO: Decodable {
            let name: String
            let browser_download_url: String
            let size: Int64
        }
        let tag_name: String
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [AssetDTO]
    }

    static func parseRelease(_ data: Data) throws -> ReleaseInfo {
        guard data.count <= 524_288,
              let dto = try? JSONDecoder().decode(GitHubReleaseDTO.self, from: data) else {
            throw Issue("无法解析 GitHub 发布信息。")
        }
        guard dto.draft != true, dto.prerelease != true else {
            throw Issue("最新条目为草稿或预发布版本，已忽略。")
        }
        guard let version = normalizeVersion(dto.tag_name) else {
            throw Issue("GitHub 发布标签版本号格式无效。")
        }
        guard let htmlURL = URL(string: dto.html_url),
              isAllowedGitHubURL(htmlURL),
              htmlURL.host?.lowercased() == "github.com",
              htmlURL.path.lowercased().hasPrefix("/" + githubRepo.lowercased() + "/") else {
            throw Issue("GitHub 发布页面链接异常。")
        }
        let expectedDMG = "Claude-US-\(version)-universal.dmg"
        guard let dmgAsset = dto.assets.first(where: { $0.name == expectedDMG }),
              dmgAsset.size > 0, dmgAsset.size <= 200_000_000,
              let dmgURL = URL(string: dmgAsset.browser_download_url),
              isAllowedGitHubURL(dmgURL) else {
            throw Issue("发布页缺少匹配的通用安装包（\(expectedDMG)）。")
        }
        guard let sumAsset = dto.assets.first(where: { $0.name == "SHA256SUMS" }),
              sumAsset.size > 0, sumAsset.size <= 65_536,
              let checksumsURL = URL(string: sumAsset.browser_download_url),
              isAllowedGitHubURL(checksumsURL) else {
            throw Issue("发布页缺少校验文件 SHA256SUMS，已拒绝无校验更新。")
        }
        var formattedDate = ""
        if let rawDate = dto.published_at {
            let iso = ISO8601DateFormatter()
            if let date = iso.date(from: rawDate) {
                formattedDate = date.formatted(date: .abbreviated, time: .shortened)
            }
        }
        let rawNotes = (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = rawNotes.count > 8192 ? String(rawNotes.prefix(8192)) + "\n…" : rawNotes
        return ReleaseInfo(
            tagName: dto.tag_name,
            version: version,
            publishedAt: formattedDate,
            notes: notes,
            htmlURL: htmlURL,
            dmgName: dmgAsset.name,
            dmgURL: dmgURL,
            dmgSize: dmgAsset.size,
            checksumsURL: checksumsURL
        )
    }

    static func parseSHA256(_ data: Data, filename: String) throws -> String {
        guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
            throw Issue("校验文件 SHA256SUMS 无法读取。")
        }
        var matches: [String] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let space = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let digest = String(line[..<space]).lowercased()
            var name = String(line[space...]).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("*") { name.removeFirst() }
            guard digest.count == 64,
                  digest.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
                continue
            }
            if name == filename {
                matches.append(digest)
            }
        }
        guard matches.count == 1 else {
            throw Issue("SHA256SUMS 缺少或包含重复的 \(filename) 校验值。")
        }
        return matches[0]
    }

    static func sha256File(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 65536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func check() async throws -> CheckResult {
        try Task.checkCancellation()
        let status: Int
        let data: Data
        #if TESTING
        if let mock = testHooks.fetchRelease {
            (status, data) = try await mock()
        } else {
            (status, data) = try await fetchLatestReleaseFromGitHub()
        }
        #else
        (status, data) = try await fetchLatestReleaseFromGitHub()
        #endif

        if status == 404 {
            throw Issue("GitHub 仓库尚无已发布的正式版本。")
        }
        if status == 403 || status == 429 {
            throw Issue("GitHub 接口请求受限，请稍后重试或点击「查看发布页」。")
        }
        guard status == 200 else {
            throw Issue("检查更新失败（GitHub HTTP \(status)）。")
        }
        let release = try parseRelease(data)
        let current = currentVersion()
        if compareVersions(release.version, current) == .orderedDescending {
            return .available(release)
        }
        return .upToDate(current: current, latest: release)
    }

    private static func fetchLatestReleaseFromGitHub() async throws -> (Int, Data) {
        let endpoint = URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest")!
        guard isAllowedGitHubURL(endpoint, apiOnly: true) else {
            throw Issue("更新地址无效。")
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        req.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("ClaudeUSLauncher/" + appVersion, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  let url = http.url, isAllowedGitHubURL(url, apiOnly: true) else {
                throw Issue("GitHub 更新响应校验异常。")
            }
            return (http.statusCode, data)
        } catch is CancellationError {
            throw CancellationError()
        } catch let issue as Issue {
            throw issue
        } catch {
            throw Issue("无法连接 GitHub 检查更新，请检查网络后重试。")
        }
    }

    private static func downloadFromGitHub(_ url: URL, to destination: URL, maxBytes: Int64,
                                           expectedSize: Int64,
                                           onProgress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        guard isAllowedGitHubURL(url) else {
            throw Issue("下载地址不是受信任的 GitHub HTTPS 链接。")
        }
        #if TESTING
        if let mock = testHooks.downloadFile {
            try await mock(url, destination, onProgress)
            return
        }
        #endif
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = false
        let delegate = StreamDownloader(destination: destination, maxBytes: maxBytes,
                                        expectedFallback: expectedSize, onProgress: onProgress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 60)
        req.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        req.setValue("ClaudeUSLauncher/" + appVersion, forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: req)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                delegate.attach(cont)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1 {
            return String(format: "%.1f MB", mb)
        }
        let kb = max(1, bytes / 1024)
        return "\(kb) KB"
    }

    static func downloadAndVerify(_ release: ReleaseInfo,
                                  targetApp: URL = Bundle.main.bundleURL,
                                  progress: @escaping @Sendable (ProgressUpdate) -> Void) async throws -> StagedApp {
        try Task.checkCancellation()
        let fm = FileManager.default
        let tempRoot: URL
        if let replacement = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                         appropriateFor: targetApp.deletingLastPathComponent(), create: true) {
            tempRoot = replacement
        } else {
            tempRoot = fm.temporaryDirectory.appendingPathComponent("claudeus-appupdate-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var keepWorkspace = false
        defer {
            if !keepWorkspace {
                try? fm.removeItem(at: tempRoot)
            }
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempRoot.path)

        // 1. Download and parse SHA256SUMS
        progress(ProgressUpdate(step: "正在下载校验文件 SHA256SUMS…", fraction: nil, detail: ""))
        let sumPath = tempRoot.appendingPathComponent("SHA256SUMS")
        try await downloadFromGitHub(release.checksumsURL, to: sumPath, maxBytes: 65_536, expectedSize: 1024) { _, _ in }
        try Task.checkCancellation()
        let sumData = try Data(contentsOf: sumPath)
        let expectedSHA = try parseSHA256(sumData, filename: release.dmgName)

        // 2. Download DMG with progress
        let dmgPath = tempRoot.appendingPathComponent(release.dmgName)
        progress(ProgressUpdate(step: "正在下载 \(release.dmgName)…", fraction: 0, detail: "0 KB / \(formatBytes(release.dmgSize))"))
        try await downloadFromGitHub(release.dmgURL, to: dmgPath, maxBytes: 200_000_000, expectedSize: release.dmgSize) { written, expected in
            let frac: Double? = expected > 0 ? min(1.0, max(0.0, Double(written) / Double(expected))) : nil
            let detail = expected > 0 ? "\(formatBytes(written)) / \(formatBytes(expected))" : formatBytes(written)
            progress(ProgressUpdate(step: "正在下载 \(release.dmgName)…", fraction: frac, detail: detail))
        }
        try Task.checkCancellation()

        // 3. Verify SHA256
        progress(ProgressUpdate(step: "正在核验 SHA256 与安装包签名…", fraction: nil, detail: ""))
        let actualSHA = try await CheckProcess.worker { try sha256File(dmgPath) }
        guard actualSHA == expectedSHA else {
            throw Issue("安装包 SHA256 校验不通过，已丢弃下载。")
        }

        // 4. Verify DMG signature, mount read-only, extract and verify Claude US.app
        let verifiedAppPath = tempRoot.appendingPathComponent("Claude US.app", isDirectory: true)
        let expectedVersion = release.version
        let current = currentVersion()
        let verifiedBuild: String = try await CheckProcess.worker {
            let fm = FileManager.default
            let deadline = ContinuousClock.now.advanced(by: .seconds(90))
            guard try CheckProcess.run("/usr/bin/codesign", ["--verify", "--strict", dmgPath.path], until: deadline) == 0 else {
                throw Issue("DMG 签名校验未通过，已丢弃下载。")
            }
            let mountPoint = tempRoot.appendingPathComponent("mnt", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard try CheckProcess.run("/usr/bin/hdiutil",
                                       ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path, dmgPath.path],
                                       until: deadline) == 0 else {
                throw Issue("无法挂载安装包镜像。")
            }
            defer {
                let detachDeadline = ContinuousClock.now.advanced(by: .seconds(20))
                if (try? CheckProcess.run("/usr/bin/hdiutil", ["detach", mountPoint.path], until: detachDeadline)) != 0 {
                    _ = try? CheckProcess.run("/usr/bin/hdiutil", ["detach", "-force", mountPoint.path], until: detachDeadline)
                }
            }
            let mountedApp = mountPoint.appendingPathComponent("Claude US.app", isDirectory: true)
            var st = stat()
            guard lstat(mountedApp.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
                throw Issue("安装包中缺少有效的 Claude US.app。")
            }
            let infoURL = mountedApp.appendingPathComponent("Contents/Info.plist")
            guard let infoData = try? Data(contentsOf: infoURL),
                  let plist = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
                  plist["CFBundleIdentifier"] as? String == "local.claudeus.launcher",
                  plist["CFBundleExecutable"] as? String == "Claude US",
                  let bundleVer = plist["CFBundleShortVersionString"] as? String,
                  let bundleBuild = plist["CFBundleVersion"] as? String,
                  !bundleBuild.isEmpty else {
                throw Issue("新版本应用信息校验失败。")
            }
            guard bundleVer == expectedVersion,
                  compareVersions(bundleVer, current) == .orderedDescending else {
                throw Issue("安装包版本（\(bundleVer)）与发布声明（\(expectedVersion)）不符。")
            }
            guard try CheckProcess.run("/usr/bin/ditto", [mountedApp.path, verifiedAppPath.path], until: deadline) == 0 else {
                throw Issue("无法解包新版应用。")
            }
            guard try CheckProcess.run("/usr/bin/codesign",
                                       ["--verify", "--deep", "--strict", "--all-architectures", verifiedAppPath.path],
                                       until: deadline) == 0 else {
                throw Issue("新版应用双架构签名校验未通过。")
            }
            let helperURL = verifiedAppPath.appendingPathComponent("Contents/Helpers/claude-us")
            try Install.verifyHelper(helperURL)
            let mainExec = verifiedAppPath.appendingPathComponent("Contents/MacOS/Claude US")
            var execSt = stat()
            guard lstat(mainExec.path, &execSt) == 0, (execSt.st_mode & S_IFMT) == S_IFREG,
                  fm.isExecutableFile(atPath: mainExec.path) else {
                throw Issue("新版主程序文件缺失或不可执行。")
            }
            return bundleBuild
        }

        keepWorkspace = true
        return StagedApp(
            release: release,
            dmgPath: dmgPath,
            expectedSHA256: expectedSHA,
            verifiedAppPath: verifiedAppPath,
            verifiedBuild: verifiedBuild,
            root: tempRoot
        )
    }

    static func canInstallInPlace(_ appURL: URL = Bundle.main.bundleURL) -> Bool {
        let resolved = appURL.standardizedFileURL
        guard resolved.pathExtension == "app" else { return false }
        let path = resolved.path
        if path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") {
            return false
        }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else {
            return false
        }
        let parent = resolved.deletingLastPathComponent().path
        return access(parent, W_OK) == 0
    }

    static func installStaged(_ staged: StagedApp, targetApp: URL = Bundle.main.bundleURL) async throws -> InstallOutcome {
        try Task.checkCancellation()
        let target = targetApp.standardizedFileURL
        guard canInstallInPlace(target) else {
            throw Issue("当前程序位置不支持原地替换，请点击「打开 DMG 手动安装」。")
        }
        let outcome: InstallOutcome = try await CheckProcess.worker {
            let fm = FileManager.default
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            // Re-verify staged app before swap
            guard try CheckProcess.run("/usr/bin/codesign",
                                       ["--verify", "--deep", "--strict", "--all-architectures", staged.verifiedAppPath.path],
                                       until: deadline) == 0 else {
                throw Issue("待安装版本签名复核失败，已取消替换。")
            }
            let stagedHelper = staged.verifiedAppPath.appendingPathComponent("Contents/Helpers/claude-us")
            try Install.verifyHelper(stagedHelper)

            let parent = target.deletingLastPathComponent()
            let sibling = parent.appendingPathComponent(".Claude US.app.update-\(UUID().uuidString)", isDirectory: true)
            var swapped = false
            defer {
                if !swapped {
                    try? fm.removeItem(at: sibling)
                }
            }
            guard try CheckProcess.run("/usr/bin/ditto", [staged.verifiedAppPath.path, sibling.path], until: deadline) == 0 else {
                throw Issue("无法准备替换副本，请检查「应用程序」目录权限。")
            }
            guard try CheckProcess.run("/usr/bin/codesign",
                                       ["--verify", "--deep", "--strict", "--all-architectures", sibling.path],
                                       until: deadline) == 0 else {
                throw Issue("替换副本签名复核失败，已取消。")
            }
            try Install.verifyHelper(sibling.appendingPathComponent("Contents/Helpers/claude-us"))

            guard renamex_np(sibling.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw Issue("原子替换应用失败，原有版本未受影响。")
            }
            swapped = true
            try? fm.removeItem(at: sibling)

            // Sync CLI protection entry if currently taken over and no CLI sessions are active.
            var gateSynced = false
            var gatePendingReason: String? = nil
            if Install.configured() {
                do {
                    try Install.ensureNoActiveSessions()
                    guard (try commandFolder.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
                        throw Issue("~/.local/bin 不能是符号链接，未自动更新保护入口。")
                    }
                    let newHelper = target.appendingPathComponent("Contents/Helpers/claude-us")
                    try Install.verifyHelper(newHelper)
                    let stagedGate = commandFolder.appendingPathComponent(".claude-us-gate-" + UUID().uuidString)
                    defer { try? fm.removeItem(at: stagedGate) }
                    try fm.copyItem(at: newHelper, to: stagedGate)
                    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagedGate.path)
                    try Install.verifyHelper(stagedGate)
                    guard rename(stagedGate.path, cliEntry.path) == 0 else {
                        throw Issue("应用已更新，但无法同步更新 ~/.local/bin/claude。重启后请在设置中点击「更新保护入口」。")
                    }
                    try Install.verifyHelper(cliEntry)
                    gateSynced = true
                } catch {
                    gatePendingReason = (error as? Issue)?.message ?? "应用已更新；重启后请在结束 CLI 会话后点击「更新保护入口」。"
                }
            }
            return InstallOutcome(version: staged.release.version, gateSynced: gateSynced, gatePendingReason: gatePendingReason)
        }
        discard(staged)
        return outcome
    }

    static func relaunchAndTerminate(_ targetApp: URL = Bundle.main.bundleURL) throws {
        let target = targetApp.standardizedFileURL.path
        let script = #"pid="$1"; app="$2"; i=0; while /bin/kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do /bin/sleep 0.1; i=$((i+1)); done; exec /usr/bin/open "$app""#
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Issue("无法安排重启，请手动重新打开 Claude US。") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attr) == 0 else { throw Issue("无法安排重启，请手动重新打开 Claude US。") }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attr, 0) == 0 else {
            throw Issue("无法安排重启，请手动重新打开 Claude US。")
        }
        for fd: Int32 in [0, 1, 2] {
            guard posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) == 0 else {
                throw Issue("无法安排重启，请手动重新打开 Claude US。")
            }
        }
        let argvStrings = ["/bin/sh", "-c", script, "_", "\(getpid())", target].map { (s: String) in strdup(s) }
        let envStrings = ["PATH=/usr/bin:/bin"].map { (s: String) in strdup(s) }
        defer {
            for item in argvStrings { free(item) }
            for item in envStrings { free(item) }
        }
        guard !argvStrings.contains(where: { $0 == nil }),
              !envStrings.contains(where: { $0 == nil }) else {
            throw Issue("无法安排重启，请手动重新打开 Claude US。")
        }
        var argv = argvStrings + [nil]
        var envp = envStrings + [nil]
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &actions, &attr, &argv, &envp) == 0, pid > 0 else {
            throw Issue("无法启动新版 Claude US，请从「应用程序」手动打开。")
        }
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    static func openDMG(_ staged: StagedApp) {
        NSWorkspace.shared.open(staged.dmgPath)
    }

    static func discard(_ staged: StagedApp?) {
        guard let staged else { return }
        try? FileManager.default.removeItem(at: staged.root)
    }
}
