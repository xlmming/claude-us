import AppKit
import SwiftUI

struct UpdateView: View {
    private enum AppPhase: Equatable {
        case idle
        case checking
        case upToDate(String, AppUpdate.ReleaseInfo?)
        case available(AppUpdate.ReleaseInfo)
        case downloading(AppUpdate.ReleaseInfo, AppUpdate.ProgressUpdate)
        case ready(AppUpdate.StagedApp)
        case installing(String)
        case failed(String)
    }

    private enum CLIPhase: Equatable {
        case idle
        case checking(String)
        case upToDate(String)
        case found(CLIUpdate.Found)
        case applying(String)
        case done(String)
        case failed(String)
    }

    let embedded: Bool
    let onBusyChange: (Bool) -> Void
    let onClose: () -> Void
    private let accent = Color(red: 0.76, green: 0.33, blue: 0.19)
    private let okGreen = Color(red: 0.06, green: 0.56, blue: 0.39)

    @State private var appPhase: AppPhase = .idle
    @State private var appTask: Task<Void, Never>?

    @State private var cliPhase: CLIPhase = .idle
    @State private var cliTask: Task<Void, Never>?
    @State private var cliAvailable: [String]
    @State private var cliCurrent: String?
    @State private var cliChoice: String
    @State private var cliConnected: Bool
    @State private var cliCurrentGate: Bool
    @State private var hasActiveSessions: Bool
    @State private var gateSyncing = false
    @State private var gateSyncNotice = ""
    @State private var gateSyncError = ""
    @State private var keepStagedDMGOnClose = false

    private var appBusy: Bool {
        switch appPhase {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    private var cliBusy: Bool {
        switch cliPhase {
        case .checking, .applying: return true
        default: return false
        }
    }

    private static func detectActiveSessions() -> Bool {
        let vers = Set(Install.candidates + [(try? selectedVersion()) ?? ""]).filter { !$0.isEmpty }
        return vers.contains { v in
            let s = codeSessions(v)
            return s.active > 0 || s.scanFailed
        }
    }

    init(autoCheck: Bool = true, embedded: Bool = false,
         onBusyChange: @escaping (Bool) -> Void = { _ in },
         onClose: @escaping () -> Void) {
        self.embedded = embedded
        self.onBusyChange = onBusyChange
        self.onClose = onClose
        let candidates = Install.candidates
        let ver = try? selectedVersion()
        _cliAvailable = State(initialValue: candidates)
        _cliCurrent = State(initialValue: ver)
        _cliChoice = State(initialValue: (candidates.contains(ver ?? "") ? ver : candidates.first) ?? "")
        _cliConnected = State(initialValue: Install.configured())
        _cliCurrentGate = State(initialValue: Install.currentGateInstalled())
        _hasActiveSessions = State(initialValue: Self.detectActiveSessions())
        self.autoCheck = autoCheck
    }

    private let autoCheck: Bool

    private func refreshCLIState() {
        cliAvailable = Install.candidates
        cliCurrent = try? selectedVersion()
        cliConnected = Install.configured()
        cliCurrentGate = Install.currentGateInstalled()
        hasActiveSessions = Self.detectActiveSessions()
        if let cliCurrent, cliAvailable.contains(cliCurrent) {
            cliChoice = cliCurrent
        } else if !cliAvailable.contains(cliChoice) {
            cliChoice = cliAvailable.first ?? ""
        }
    }

    private func cancelAppWork(discardStaged: Bool = true) {
        appTask?.cancel()
        appTask = nil
        if discardStaged, case .ready(let staged) = appPhase {
            AppUpdate.discard(staged)
        }
        if discardStaged || appBusy {
            appPhase = .idle
        }
    }

    private func cancelCLIWork() {
        cliTask?.cancel()
        cliTask = nil
        if case .found(let found) = cliPhase {
            CLIUpdate.discard(found)
        }
        cliPhase = .idle
    }

    private var appBadge: (String, Color) {
        switch appPhase {
        case .idle: return ("未检查", .secondary)
        case .checking: return ("检查中", Color(red: 0.88, green: 0.65, blue: 0.08))
        case .upToDate: return ("已是最新", okGreen)
        case .available(let rel): return ("新版本 v\(rel.version)", accent)
        case .downloading: return ("下载中", Color(red: 0.88, green: 0.65, blue: 0.08))
        case .ready(let staged): return ("v\(staged.release.version) 已就绪", okGreen)
        case .installing: return ("安装中", Color(red: 0.88, green: 0.65, blue: 0.08))
        case .failed: return ("检查失败", .red)
        }
    }

    var body: some View {
        let anyBusy = appBusy || cliBusy || gateSyncing
        VStack(alignment: .leading, spacing: embedded ? 0 : 14) {
            if embedded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        appUpdateCard
                        cliUpdateCard
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Divider()
                HStack {
                    Text("不会自动启动 Claude 桌面版，不修改个人资料。")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("返回总览") {
                        cleanupAndClose()
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(anyBusy)
                }
                .controlSize(.large)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            } else {
                // Header
                HStack(spacing: 12) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 50, height: 50)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("软件更新").font(.system(size: 20, weight: .semibold))
                        let buildText = AppUpdate.currentBuild.isEmpty ? "" : " (Build \(AppUpdate.currentBuild))"
                        Text("Claude US \(AppUpdate.currentVersion())\(buildText)  ·  GitHub Releases")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link("发布页", destination: githubReleasesURL)
                        .font(.callout)
                }

                Divider()
                appUpdateCard
                cliUpdateCard
                HStack {
                    Text("不会自动启动 Claude 桌面版，不修改个人资料。")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("关闭") {
                        cleanupAndClose()
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(anyBusy)
                }
                .controlSize(.large)
            }
        }
        .padding(embedded ? 0 : 22)
        .frame(width: embedded ? nil : 512, alignment: .topLeading)
        .frame(
            maxWidth: embedded ? .infinity : nil,
            maxHeight: embedded ? .infinity : nil,
            alignment: .topLeading
        )
        .modifier(StandaloneFixedSize(enabled: !embedded))
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: anyBusy) { _, busy in
            onBusyChange(busy)
        }
        .onAppear {
            refreshCLIState()
            if autoCheck, case .idle = appPhase {
                startAppCheck()
            }
        }
        .onDisappear {
            onBusyChange(false)
            cancelAppWork(discardStaged: !keepStagedDMGOnClose)
            cancelCLIWork()
        }
    }

    @ViewBuilder private var appUpdateCard: some View {
            // Card 1: Claude US App Self-Update (GitHub Releases)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Claude US 启动器", systemImage: "globe.americas.fill")
                        .font(.headline).foregroundStyle(.primary)
                    if embedded {
                        Link("GitHub 发布页", destination: githubReleasesURL)
                            .font(.caption)
                    }
                    Spacer()
                    let badge = appBadge
                    Text(badge.0)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(badge.1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(badge.1.opacity(0.12), in: Capsule())
                }

                HStack {
                    Text("当前版本 \(AppUpdate.currentVersion()) · Apple Silicon / Intel 通用版")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if case .idle = appPhase {
                        Button("检查更新") { startAppCheck() }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else if case .upToDate = appPhase {
                        Button("重新检查") { startAppCheck() }
                            .buttonStyle(.bordered).controlSize(.small)
                    } else if case .failed = appPhase {
                        Button("重试") { startAppCheck() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }

                switch appPhase {
                case .idle:
                    Text("从 GitHub 仓库 \(githubRepo) 检查新版本，下载后强制校验 SHA256 与双架构签名。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                case .checking:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在连接 GitHub Releases 检查更新…")
                            .font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Button("取消") { cancelAppWork() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }

                case .upToDate(let cur, let latest):
                    HStack(spacing: 7) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(okGreen)
                        if let latest, !latest.publishedAt.isEmpty {
                            Text("已是最新版本 \(cur)（发布于 \(latest.publishedAt)）")
                                .font(.callout).foregroundStyle(okGreen)
                        } else {
                            Text("已是最新版本 \(cur)")
                                .font(.callout).foregroundStyle(okGreen)
                        }
                    }

                case .available(let release):
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("发现新版本 \(release.tagName)")
                                .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(accent)
                            if !release.publishedAt.isEmpty {
                                Text("· \(release.publishedAt)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(AppUpdate.formatBytes(release.dmgSize))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !release.notes.isEmpty {
                            ScrollView {
                                Text(release.notes)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 96)
                            .padding(8)
                            .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
                        }
                        HStack {
                            Link("在 GitHub 查看", destination: release.htmlURL)
                                .font(.callout)
                            Spacer()
                            Button("下载并校验 \(release.tagName)") { startAppDownload(release) }
                                .buttonStyle(.borderedProminent).tint(accent)
                        }
                    }
                    .padding(10)
                    .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))

                case .downloading(_, let prog):
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(prog.step).font(.callout).foregroundStyle(.primary)
                            Spacer()
                            if !prog.detail.isEmpty {
                                Text(prog.detail).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        if let frac = prog.fraction {
                            ProgressView(value: frac, total: 1.0)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        HStack {
                            Spacer()
                            Button("取消下载") { cancelAppWork() }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    }

                case .ready(let staged):
                    let inPlace = AppUpdate.canInstallInPlace()
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.shield.fill").foregroundStyle(okGreen)
                            Text("v\(staged.release.version)（Build \(staged.verifiedBuild)）已通过 SHA256 与双架构签名校验")
                                .font(.callout.weight(.medium)).foregroundStyle(okGreen)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(inPlace
                             ? "将原子替换当前应用程序并自动重启。你的出口配置、文件授权、备份与隔离资料会全部保留。"
                             : "当前运行位置无法原地替换，请点击「打开 DMG 手动安装」将新版拖入「应用程序」。")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Button("取消") { cancelAppWork() }.buttonStyle(.bordered)
                            Spacer()
                            if inPlace {
                                Button("打开 DMG") {
                                    keepStagedDMGOnClose = true
                                    AppUpdate.openDMG(staged)
                                }.buttonStyle(.bordered)
                                Button("立即安装并重启") { installAppUpdate(staged) }
                                    .buttonStyle(.borderedProminent).tint(okGreen)
                                    .disabled(cliBusy || gateSyncing)
                            } else {
                                Button("打开 DMG 手动安装") {
                                    keepStagedDMGOnClose = true
                                    AppUpdate.openDMG(staged)
                                }.buttonStyle(.borderedProminent).tint(okGreen)
                            }
                        }
                    }
                    .padding(10)
                    .background(okGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))

                case .installing(let ver):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在原子替换至 \(ver) 并准备重启…")
                            .font(.callout).foregroundStyle(.secondary)
                    }

                case .failed(let msg):
                    Text(msg)
                        .font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if cliConnected && !cliCurrentGate {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("当前 CLI 保护入口版本不一致，建议立即同步")
                            .font(.system(size: 12)).foregroundStyle(.orange)
                        Spacer()
                        Button(gateSyncing ? "更新中…" : "更新保护入口") { syncGateNow() }
                            .buttonStyle(.borderedProminent).tint(okGreen).controlSize(.small)
                            .disabled(gateSyncing || hasActiveSessions || appBusy || cliBusy)
                    }
                    .padding(8)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                }
                if !gateSyncNotice.isEmpty {
                    Text(gateSyncNotice).font(.caption).foregroundStyle(okGreen)
                } else if !gateSyncError.isEmpty {
                    Text(gateSyncError).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var cliUpdateCard: some View {
            // Card 2: Official Claude Code CLI Isolated Update
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("官方 Claude Code CLI", systemImage: "terminal")
                        .font(.headline)
                    Spacer()
                    if cliAvailable.isEmpty {
                        Text("未安装").font(.callout).foregroundStyle(.secondary)
                    } else if cliConnected {
                        Text(cliCurrentGate ? "● 已接管 · \(cliCurrent ?? cliChoice)" : "● 入口待更新")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(cliCurrentGate ? okGreen : .orange)
                    } else {
                        Text("未接管（原版）").font(.callout).foregroundStyle(.orange)
                    }
                }

                if cliAvailable.isEmpty {
                    Text("未检测到本地官方 CLI（~/.local/share/claude/versions/）。安装官方 Claude Code 后可在设置中一键接管。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !cliConnected {
                    Text("当前尚未接管默认 claude 命令。请先在「启动器设置」中一键替换默认命令后再使用隔离更新。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 8) {
                        if cliAvailable.count > 1 {
                            Picker("", selection: $cliChoice) {
                                ForEach(cliAvailable, id: \.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width: 112).disabled(cliBusy || gateSyncing)
                            if cliCurrentGate && cliChoice != cliCurrent {
                                Button("切换版本") { switchCLIVersion() }
                                    .buttonStyle(.borderedProminent).tint(okGreen).controlSize(.small)
                                    .disabled(cliBusy || gateSyncing || hasActiveSessions)
                            }
                        } else {
                            Text("当前受保护版本  \(cliCurrent ?? cliChoice)")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("检查 CLI 更新…") { startCLICheck() }
                            .buttonStyle(.bordered)
                            .disabled(!cliCurrentGate || hasActiveSessions || cliBusy || appBusy || gateSyncing)
                    }

                    if hasActiveSessions {
                        Text("请先结束正在运行的 Claude Code 会话后再检查或切换 CLI 版本。")
                            .font(.system(size: 12)).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    switch cliPhase {
                    case .idle:
                        Text("先核验指定出口，再在隔离临时目录下载官方最新版并校验签名，全程不改动当前保护入口。")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    case .checking(let step):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(step).font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") { cancelCLIWork() }
                                .buttonStyle(.bordered).controlSize(.small)
                        }
                    case .upToDate(let v):
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(okGreen)
                            Text("官方 CLI 已是最新版本 \(v)")
                                .font(.callout).foregroundStyle(okGreen)
                        }
                    case .found(let found):
                        VStack(alignment: .leading, spacing: 8) {
                            Text("发现官方新版本 \(found.version)（签名已核验）")
                                .font(.callout.weight(.medium)).foregroundStyle(okGreen)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("取消") { cancelCLIWork() }.buttonStyle(.bordered)
                                Spacer()
                                Button("切换到 \(found.version) 并接管") { applyCLIUpdate(found) }
                                    .buttonStyle(.borderedProminent).tint(okGreen)
                                    .disabled(hasActiveSessions || appBusy || gateSyncing)
                            }
                        }
                        .padding(10)
                        .background(okGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                    case .applying(let v):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在切换到 \(v) 并保持接管…")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    case .done(let msg):
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(okGreen)
                            Text(msg).font(.callout).foregroundStyle(okGreen)
                        }
                    case .failed(let msg):
                        Text(msg).font(.callout).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func cleanupAndClose() {
        cancelAppWork(discardStaged: !keepStagedDMGOnClose)
        cancelCLIWork()
        onClose()
    }

    private func startAppCheck() {
        guard !appBusy else { return }
        cancelAppWork()
        keepStagedDMGOnClose = false
        appPhase = .checking
        appTask = Task { @MainActor in
            defer { appTask = nil }
            do {
                let result = try await AppUpdate.check()
                guard !Task.isCancelled else { appPhase = .idle; return }
                switch result {
                case .upToDate(let current, let latest):
                    appPhase = .upToDate(current, latest)
                case .available(let release):
                    appPhase = .available(release)
                }
            } catch is CancellationError {
                appPhase = .idle
            } catch {
                guard !Task.isCancelled else { appPhase = .idle; return }
                appPhase = .failed((error as? Issue)?.message ?? "检查更新失败，请稍后重试。")
            }
        }
    }

    private func startAppDownload(_ release: AppUpdate.ReleaseInfo) {
        guard !appBusy else { return }
        cancelAppWork()
        keepStagedDMGOnClose = false
        appPhase = .downloading(release, AppUpdate.ProgressUpdate(step: "准备下载…", fraction: nil, detail: ""))
        appTask = Task { @MainActor in
            defer { appTask = nil }
            do {
                let staged = try await AppUpdate.downloadAndVerify(release) { update in
                    Task { @MainActor in
                        if case .downloading(let rel, _) = appPhase {
                            appPhase = .downloading(rel, update)
                        }
                    }
                }
                guard !Task.isCancelled else {
                    AppUpdate.discard(staged)
                    appPhase = .idle
                    return
                }
                appPhase = .ready(staged)
            } catch is CancellationError {
                appPhase = .available(release)
            } catch {
                guard !Task.isCancelled else { appPhase = .available(release); return }
                appPhase = .failed((error as? Issue)?.message ?? "下载或校验安装包失败，请重试。")
            }
        }
    }

    private func installAppUpdate(_ staged: AppUpdate.StagedApp) {
        guard !appBusy, !cliBusy, !gateSyncing else { return }
        appPhase = .installing(staged.release.version)
        appTask = Task { @MainActor in
            defer { appTask = nil }
            do {
                let outcome = try await AppUpdate.installStaged(staged)
                if let pending = outcome.gatePendingReason {
                    gateSyncError = pending
                }
                try AppUpdate.relaunchAndTerminate()
            } catch is CancellationError {
                AppUpdate.discard(staged)
                appPhase = .idle
            } catch {
                AppUpdate.discard(staged)
                appPhase = .failed((error as? Issue)?.message ?? "替换安装失败，请尝试打开 DMG 手动安装。")
            }
        }
    }

    private func syncGateNow() {
        hasActiveSessions = Self.detectActiveSessions()
        guard !gateSyncing, !hasActiveSessions, let ver = cliCurrent ?? cliAvailable.first else { return }
        gateSyncing = true
        gateSyncNotice = ""
        gateSyncError = ""
        Task { @MainActor in
            defer { gateSyncing = false }
            do {
                try await CheckProcess.worker {
                    try Install.validateChoice(ver)
                    try Install.bind(ver)
                }
                refreshCLIState()
                gateSyncNotice = "保护入口已同步更新至当前版本。"
            } catch {
                hasActiveSessions = Self.detectActiveSessions()
                gateSyncError = (error as? Issue)?.message ?? "同步保护入口失败。"
            }
        }
    }

    private func switchCLIVersion() {
        hasActiveSessions = Self.detectActiveSessions()
        guard !gateSyncing, !cliBusy, !hasActiveSessions, !cliChoice.isEmpty else { return }
        gateSyncing = true
        gateSyncNotice = ""
        gateSyncError = ""
        Task { @MainActor in
            defer { gateSyncing = false }
            do {
                let target = cliChoice
                try await CheckProcess.worker {
                    try Install.validateChoice(target)
                    try Install.bind(target)
                }
                refreshCLIState()
                cliPhase = .done("已切换到受保护版本 \(target)。")
            } catch {
                hasActiveSessions = Self.detectActiveSessions()
                cliPhase = .failed((error as? Issue)?.message ?? "切换 CLI 版本失败。")
            }
        }
    }

    private func startCLICheck() {
        hasActiveSessions = Self.detectActiveSessions()
        guard !cliBusy, !appBusy, !gateSyncing, cliCurrentGate, !hasActiveSessions else { return }
        cancelCLIWork()
        cliPhase = .checking("正在核验出口…")
        cliTask = Task { @MainActor in
            defer { cliTask = nil }
            do {
                let outcome = try await CLIUpdate.check { step in
                    Task { @MainActor in
                        if case .checking = cliPhase {
                            cliPhase = .checking(step)
                        }
                    }
                }
                guard !Task.isCancelled else {
                    if case .newer(let found) = outcome { CLIUpdate.discard(found) }
                    cliPhase = .idle
                    return
                }
                switch outcome {
                case .upToDate(let v):
                    cliPhase = .upToDate(v)
                case .newer(let found):
                    hasActiveSessions = Self.detectActiveSessions()
                    cliPhase = .found(found)
                }
            } catch is CancellationError {
                cliPhase = .idle
            } catch {
                guard !Task.isCancelled else { cliPhase = .idle; return }
                hasActiveSessions = Self.detectActiveSessions()
                cliPhase = .failed((error as? Issue)?.message ?? "检查 CLI 更新失败，请稍后重试。")
            }
        }
    }

    private func applyCLIUpdate(_ found: CLIUpdate.Found) {
        hasActiveSessions = Self.detectActiveSessions()
        guard !cliBusy, !appBusy, !gateSyncing, !hasActiveSessions else { return }
        cliPhase = .applying(found.version)
        cliTask = Task { @MainActor in
            defer { cliTask = nil }
            do {
                let newVersion = try await CLIUpdate.apply(found)
                refreshCLIState()
                cliPhase = .done("已切换到官方版本 \(newVersion) 并保持接管。")
            } catch is CancellationError {
                CLIUpdate.discard(found)
                cliPhase = .idle
            } catch {
                CLIUpdate.discard(found)
                hasActiveSessions = Self.detectActiveSessions()
                cliPhase = .failed((error as? Issue)?.message ?? "切换 CLI 版本失败，请重试。")
            }
        }
    }
}
