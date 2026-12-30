import AppKit
import Foundation
import CFNetwork
import Darwin

let appVersion = "1.0"
let githubRepo = "xlmming/claude-us"
let githubReleasesURL = URL(string: "https://github.com/" + githubRepo + "/releases")!
let bundleID = "com.anthropic.claudefordesktop"
let storage = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Claude US Launcher", isDirectory: true)
let profile = storage.appendingPathComponent("US Profile", isDirectory: true)
let codeProfile = storage.appendingPathComponent("Code US Profile", isDirectory: true)
let zone = "America/New_York"
let environment = ["TZ": zone, "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
let arguments = ["--user-data-dir=" + profile.path, "--lang=en-US", "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
struct Issue: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

func ensureStorage() throws {
    try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
    let flags = try storage.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey])
    guard flags.isDirectory == true && flags.isSymbolicLink != true else { throw Issue("请检查启动器设置目录。") }
}
func storePrivate(_ data: Data, to file:URL) throws {
    if (try? file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == true { throw Issue("请检查设置文件的位置。") }
    try data.write(to:file,options:.atomic)
    try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
}

struct Policy: Codable, Equatable {
    let expectedIPv4: String
    var approvedBuild: String
    static let file = storage.appendingPathComponent("LauncherPolicy.json")
    static func read() throws -> Policy {
        guard let data = try? Data(contentsOf: file), let p = try? JSONDecoder().decode(Policy.self, from: data),
              isIPv4(p.expectedIPv4), !p.approvedBuild.isEmpty else {
            throw Issue("无法读取出口和版本设置，请检查 LauncherPolicy.json。")
        }
        return p
    }
    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try ensureStorage()
        try storePrivate(encoder.encode(self), to: Self.file)
    }
}
func isIPv4(_ s: String) -> Bool {
    var addr = in_addr()
    return s.utf8.count <= 15 && !s.utf8.contains(0) && inet_pton(AF_INET, s, &addr) == 1
}

struct Target: Equatable, Sendable {
    let url: URL
    let version: String
    let build: String
    let stamp: String
    var identity: String { version + "/" + build }
    static func locate() throws -> Target {
        let home = FileManager.default.homeDirectoryForCurrentUser
        for base in [URL(fileURLWithPath: "/"), home] {
            let dir = base.appendingPathComponent("Applications/Claude.app", isDirectory: true)
            let info = dir.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: info),
                  let p = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  p["CFBundleIdentifier"] as? String == bundleID,
                  let version = p["CFBundleShortVersionString"] as? String,
                  let build = p["CFBundleVersion"] as? String,
                  p["CFBundleExecutable"] as? String == "Claude"
            else { continue }
            let stamp = try [dir, info, dir.appendingPathComponent("Contents/MacOS/Claude")].map { path in
                let a = try FileManager.default.attributesOfItem(atPath: path.path)
                guard let d = a[.modificationDate] as? Date, let n = a[.systemFileNumber] as? NSNumber
                else { throw Issue("无法核对 Claude 文件信息。") }
                return "\(n.stringValue)/\(d.timeIntervalSince1970)"
            }.joined(separator: "|")
            return Target(url: dir, version: version, build: build, stamp: stamp)
        }
        throw Issue("在应用程序文件夹中未找到 Claude，或升级尚未完成。")
    }
    func verify() throws {
        let result = try CheckProcess.run("/usr/bin/codesign", ["--verify", "--strict", "-R",
            #"=anchor apple generic and identifier "com.anthropic.claudefordesktop" and certificate leaf[subject.OU] = "Q6L2SF6YDW""#, url.path],
            until: .now.advanced(by: .seconds(25)))
        guard result == 0 else { throw Issue("Claude 签名校验未通过。若正在更新，请等待完成后再检查。") }
        guard try Self.locate() == self else { throw Issue("检查期间 Claude 文件发生变化，请等待更新完成后再试。") }
    }
}
func launchConfig() -> NSWorkspace.OpenConfiguration {
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.arguments = arguments
    var desktopEnv = environment
    desktopEnv["CLAUDE_CONFIG_DIR"] = codeProfile.path
    cfg.environment = desktopEnv
    cfg.activates = true
    cfg.createsNewApplicationInstance = false
    return cfg
}

// Inspect the launched main process in memory. No raw argv or environment is ever logged.
struct Flags: Equatable {
    let timezone: Bool
    let language: Bool
    let directory: Bool
    var all: Bool { timezone && language && directory }
    static func inspect(_ pid: pid_t) -> Flags? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4, size <= 8388608 else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        guard (1...4096).contains(argc), let end = buf[4..<size].firstIndex(of: 0) else { return nil }
        var pos = end
        while pos < size && buf[pos] == 0 { pos += 1 }
        func field() -> ArraySlice<UInt8>? {
            guard pos < size, let i = buf[pos..<size].firstIndex(of: 0) else { return nil }
            defer { pos = i + 1 }
            return buf[pos..<i]
        }
        var argv: [String] = []
        for _ in 0..<argc {
            guard let v = field() else { return nil }
            argv.append(String(decoding: v, as: UTF8.self))
        }
        var tz = false, lang = false, lc = false, codeDir = false
        while let x = field(), !x.isEmpty {
            if x.elementsEqual(("TZ=" + zone).utf8) { tz = true }
            if x.elementsEqual("LANG=en_US.UTF-8".utf8) { lang = true }
            if x.elementsEqual("LC_ALL=en_US.UTF-8".utf8) { lc = true }
            if x.elementsEqual(("CLAUDE_CONFIG_DIR=" + codeProfile.path).utf8) { codeDir = true }
        }
        func hasPair(_ name: String, _ value: String) -> Bool {
            guard let i = argv.firstIndex(of: name), i + 1 < argv.count else { return false }
            return argv[i+1] == value
        }
        return Flags(timezone: tz, language: lang && lc && argv.contains("--lang=en-US")
            && hasPair("-AppleLanguages", "(en-US)") && hasPair("-AppleLocale", "en_US"),
            directory: argv.contains("--user-data-dir=" + profile.path) && codeDir)
    }
}

enum Endpoint: CaseIterable {
    case aws, cloudflare
    var url: URL {
        self == .aws ? URL(string: "https://checkip.amazonaws.com/")! : URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    }
    func parse(_ data: Data) -> String? {
        guard data.count < 8192, let s = String(data: data, encoding: .utf8) else { return nil }
        if self == .aws {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmed.isEmpty && !trimmed.contains(where: \.isNewline) ? trimmed : nil
        }
        let matches = s.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("ip=") }
        return matches.count == 1 ? String(matches[0].dropFirst(3)) : nil
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
// Infrastructure errors can be retried. Do not retry a different address, an
// invalid response, a rejected certificate, a redirect or an HTTP rate limit.
enum ProbeReply: Equatable {
    case address(String)
    case transient
    case rejected

    static func transport(_ error: Error) -> Self {
        let e = error as NSError
        guard e.domain == NSURLErrorDomain else { return .rejected }
        switch URLError.Code(rawValue:e.code) {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet:
            return .transient
        case .secureConnectionFailed:
            // A socket reset partway through the TLS handshake can arrive as -1200.
            // Never bypass trust evaluation or retry a reported trust failure.
            guard e.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] == nil else {return .rejected}
            if let cause=e.userInfo[NSUnderlyingErrorKey] as? NSError,
               cause.domain == NSURLErrorDomain, (-1206 ... -1201).contains(cause.code) {return .rejected}
            return .transient
        default: return .rejected
        }
    }
    static func response(_ site: Endpoint, _ data: Data, _ response: URLResponse) -> Self {
        guard let http=response as? HTTPURLResponse, http.url == site.url else {return .rejected}
        if [408,500,502,503,504].contains(http.statusCode), http.value(forHTTPHeaderField:"Retry-After") == nil {
            return .transient
        }
        guard http.statusCode == 200, let address=site.parse(data), !address.isEmpty else {return .rejected}
        return .address(address)
    }
}

func probe(_ site: Endpoint, _ session: URLSession, timeout:TimeInterval) async -> ProbeReply {
    var request = URLRequest(url:site.url,cachePolicy:.reloadIgnoringLocalAndRemoteCacheData,timeoutInterval:timeout)
    request.setValue("no-cache, no-store",forHTTPHeaderField:"Cache-Control")
    request.setValue("ClaudeUSLauncher/" + appVersion,forHTTPHeaderField:"User-Agent")
    do {
        let (data,response)=try await session.data(for:request)
        return .response(site,data,response)
    } catch {
        return .transport(error)
    }
}

struct TemporaryProbeFailure: Error {}
let incompleteProbe = Issue("未能取得两份有效的出口结果，请检查网络后重试。")

// A mismatch on either endpoint outranks a transient failure on its peer.
// Throwing immediately also cancels the other request on a hard failure.
func requireBoth(_ expected:String, fetch:@escaping @Sendable (Endpoint) async -> ProbeReply) async throws {
    guard isIPv4(expected) else {throw incompleteProbe}
    try await withThrowingTaskGroup(of:ProbeReply.self) { group in
        for site in Endpoint.allCases {
            group.addTask { await fetch(site) }
        }
        var matched=0
        for try await result in group {
            try Task.checkCancellation()
            switch result {
            case .address(let address):
                guard address == expected else {
                    throw Issue("出口与指定住宅 IP 不符。请检查路由器节点、代理开关和当前网络。")
                }
                matched += 1
            case .rejected: throw Issue("出口检测响应或安全校验异常，本次检查未通过。")
            case .transient: break
            }
        }
        try Task.checkCancellation()
        guard matched==2 else {throw TemporaryProbeFailure()}
    }
}

func checkPath() throws {
    guard let options = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String:Any] else {
        throw Issue("无法读取本机代理状态，请稍后重试。")
    }
    let keys = ["HTTPEnable", "HTTPSEnable", "SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"]
    if keys.contains(where: { (options[$0] as? NSNumber)?.boolValue == true }) {
        throw Issue("Mac 系统代理已启用，无法核对应用与路由器的路径是否一致。请检查网络设置。")
    }
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { throw Issue("无法检查本机网络接口。") }
    defer { freeifaddrs(first) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let item = cursor {
        let row = item.pointee
        cursor = row.ifa_next
        guard (Int32(row.ifa_flags) & IFF_UP) != 0, let addr = row.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET6 else { continue }
        let prefix = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr.__u6_addr.__u6_addr8.0 }
        if (prefix & 0xe0) == 0x20 { throw Issue("检测到公网 IPv6 地址，当前仅核对 IPv4 住宅出口。请先确认 IPv6 路径。") }
    }
}
// Each attempt owns a new ephemeral session, with no cross-attempt cache.
func checkRound(_ policy:Policy, limit:TimeInterval) async throws {
    let initialPath=routeKey()
    guard initialPath != 0 else {throw Issue("网络设置暂时不可读，请重试。")}
    try Task.checkCancellation()
    try checkPath()
    let config=URLSessionConfiguration.ephemeral
    config.urlCache=nil
    config.httpCookieStorage=nil
    config.urlCredentialStorage=nil
    config.timeoutIntervalForResource=limit
    config.waitsForConnectivity=false
    let session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
    defer {session.invalidateAndCancel()}
    try await requireBoth(policy.expectedIPv4) { site in
        await probe(site,session,timeout:min(7,limit))
    }
    try Task.checkCancellation()
    try checkPath()
    guard routeKey()==initialPath else {throw Issue("探测期间网络已变化，请重新检查。")}
}

func checkIP(_ policy:Policy) async throws {
    // Desktop launch and its existing monitoring loop own their retry policy.
    do {try await checkRound(policy,limit:9)}
    catch is TemporaryProbeFailure {throw incompleteProbe}
}

func preflight() async throws -> (Target, Policy) {
    let policy = try Policy.read()
    let target = try Target.locate()
    async let verified: Void = CheckProcess.worker { try target.verify() }
    try await checkIP(policy)
    try await verified
    try Task.checkCancellation()
    guard try Policy.read() == policy, try Target.locate() == target else {
        throw Issue("版本或配置在检查过程中有变化，请重试。")
    }
    return (target, policy)
}

// macOS emits identical path notifications. Compare the path and the active
// network configuration in memory so they don't repeatedly trigger probes.
import SystemConfiguration
let monitoredKeys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6",
                     "State:/Network/Global/DNS", "State:/Network/Global/Proxies",
                     "Setup:/Network/Global/Proxies"]
private let routeStoreLock = NSLock()
private var sharedRouteStore: SCDynamicStore?
func routeKey() -> Int {
    routeStoreLock.lock()
    defer { routeStoreLock.unlock() }
    if sharedRouteStore == nil {
        sharedRouteStore = SCDynamicStoreCreate(nil, "ClaudeUSNetwork" as CFString, nil, nil)
    }
    guard let store = sharedRouteStore else { return 0 }
    var h = Hasher()
    for key in monitoredKeys {
        if let state = SCDynamicStoreCopyValue(store, key as CFString) as? [String:Any] {
            if let data = try? PropertyListSerialization.data(fromPropertyList:state, format:.xml, options:0) { h.combine(data) }
            if let device = state["PrimaryInterface"] as? String {
                let path = "State:/Network/Interface/" + device + "/" + key.split(separator:"/").last!
                if let link = SCDynamicStoreCopyValue(store, path as CFString) as? [String:Any] {
                    h.combine(link["Addresses"] as? [String])
                }
            }
        }
    }
    return h.finalize()
}
