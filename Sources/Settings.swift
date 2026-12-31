import SwiftUI
import AppKit

private struct ProminentActionButton: View {
    let title: String
    let icon: String
    let fill: Color
    var disabled: Bool = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(disabled ? Color.secondary.opacity(0.35) : fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(disabled ? 0.06 : 0.18), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct SettingsView:View {
    private enum CLIUpdatePhase: Equatable {
        case idle
        case checking(String)
        case upToDate(String)
        case found(CLIUpdate.Found)
        case applying(String)
        case failed(String)
    }

    let previous:Policy?
    let embedded: Bool
    let onBusyChange: (Bool) -> Void
    let onNavigateTab: ((AppTab) -> Void)?
    let onClose: (Bool) -> Void
    private let accent = Color(red:0.76,green:0.33,blue:0.19)
    private let okGreen = Color(red:0.06,green:0.56,blue:0.39)
    private let restoreRed = Color(red:0.78,green:0.23,blue:0.21)
    @State private var showAccess = false
    @State private var showUpdates = false
    @State private var confirmRestore = false
    @State private var available: [String]
    @State private var ip: String
    @State private var bind: Bool
    @State private var choice: String
    @State private var current: String?
    @State private var connected: Bool
    @State private var currentGate: Bool
    @State private var hasActiveSessions: Bool
    @State private var working = false
    @State private var error = ""
    @State private var notice = ""
    @State private var bindingOnly = false
    @State private var cliMutated = false
    @State private var updatePhase: CLIUpdatePhase = .idle
    @State private var updateTask: Task<Void, Never>?

    private var updateBusy: Bool {
        switch updatePhase {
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

    init(previous:Policy?,
         embedded: Bool = false,
         onBusyChange: @escaping (Bool) -> Void = { _ in },
         onNavigateTab: ((AppTab) -> Void)? = nil,
         onClose:@escaping (Bool) -> Void) {
        self.previous = previous
        self.embedded = embedded
        self.onBusyChange = onBusyChange
        self.onNavigateTab = onNavigateTab
        self.onClose = onClose
        let candidates = Install.candidates
        let ver = try? selectedVersion()
        let isConn = Install.configured()
        let isCurrent = Install.currentGateInstalled()
        _available = State(initialValue: candidates)
        _ip = State(initialValue: previous?.expectedIPv4 ?? "")
        _choice = State(initialValue: (candidates.contains(ver ?? "") ? ver : candidates.first) ?? "")
        _current = State(initialValue: ver)
        _connected = State(initialValue: isConn)
        _currentGate = State(initialValue: isCurrent)
        _hasActiveSessions = State(initialValue: Self.detectActiveSessions())
        // On first setup, enable one-click claude takeover by default when official CLI is installed.
        _bind = State(initialValue: previous == nil ? !candidates.isEmpty : false)
    }
    private var header:String {previous == nil ? "设置 Claude US" : "启动器设置"}
    private func refreshCLIState() {
        available = Install.candidates
        current = try? selectedVersion()
        connected = Install.configured()
        currentGate = Install.currentGateInstalled()
        hasActiveSessions = Self.detectActiveSessions()
        if let current, available.contains(current) {
            choice = current
        } else if !available.contains(choice) {
            choice = available.first ?? ""
        }
    }
    private func cancelCLIUpdate() {
        updateTask?.cancel()
        updateTask = nil
        if case .found(let found) = updatePhase {
            CLIUpdate.discard(found)
        }
        updatePhase = .idle
    }
    var body:some View {
        let anyBusy = working || updateBusy
        VStack(alignment:.leading,spacing: embedded ? 0 : 15) {
            if embedded {
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        settingsFormBody
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Divider()
                HStack {
                    Button("使用说明") {
                        if let url=Bundle.main.url(forResource:"使用说明",withExtension:"txt") {NSWorkspace.shared.open(url)}
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                    Button(cliMutated ? "完成" : "返回总览") {
                        cancelCLIUpdate()
                        onClose(false)
                    }.keyboardShortcut(.cancelAction).disabled(working || updateBusy)
                    Button(working ? "正在核对…" : "验证并保存") {submit()}
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .tint(accent).disabled(working || updateBusy || ip.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                .controlSize(.large)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            } else {
                HStack(spacing:12) {
                    Image(nsImage:NSApplication.shared.applicationIconImage).resizable().frame(width:55,height:55)
                    VStack(alignment:.leading,spacing:4) {
                        Text(header).font(.system(size:21,weight:.semibold))
                        Text("纽约时间  ·  English (US)  ·  默认不自启桌面版").foregroundStyle(.secondary).font(.system(size:12))
                    }
                    Spacer()
                    Text(appVersion).font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                settingsFormBody
                HStack {
                    Button("使用说明") {
                        if let url=Bundle.main.url(forResource:"使用说明",withExtension:"txt") {NSWorkspace.shared.open(url)}
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                    if previous != nil {
                        Button("软件更新…") {
                            cancelCLIUpdate()
                            if let nav = onNavigateTab { nav(.updates) }
                            else { showUpdates = true }
                        }.buttonStyle(.link).disabled(working || updateBusy)
                    }
                    Spacer()
                    if working { ProgressView().controlSize(.small) }
                    Button(previous == nil ? "退出" : (cliMutated ? "完成" : "取消")) {
                        cancelCLIUpdate()
                        onClose(false)
                    }.keyboardShortcut(.cancelAction).disabled(working || updateBusy)
                    Button(working ? "正在核对…" : "验证并保存") {submit()}
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .tint(accent).disabled(working || updateBusy || ip.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }.controlSize(.large)
            }
        }
        .padding(embedded ? 0 : 24)
        .frame(width: embedded ? nil : 452, alignment: .topLeading)
        .frame(
            maxWidth: embedded ? .infinity : nil,
            maxHeight: embedded ? .infinity : nil,
            alignment: .topLeading
        )
        .modifier(StandaloneFixedSize(enabled: !embedded))
        .onChange(of: anyBusy) { _, busy in onBusyChange(busy) }
        .onDisappear { onBusyChange(false); cancelCLIUpdate() }
        .sheet(isPresented:$showAccess) {AccessView{showAccess=false}}
        .sheet(isPresented:$showUpdates) {UpdateView{showUpdates=false; cliMutated=true; refreshCLIState()}}
        .alert("还原原版 claude 命令？",isPresented:$confirmRestore) {
            Button("取消",role:.cancel) {}
            Button("确认还原",role:.destructive) { restoreNow() }
        } message: {
            Text("将优先恢复 ~/.local/bin/claude 原有的文件或链接。备份损坏时将停止还原。还原后，终端和Liming Code 调用 claude 将不再经过出口 IP 核验、环境清洗与文件沙盒保护（独立的 Code US Profile 资料目录会保留，随时可重新一键替换）。")
        }
    }

    @ViewBuilder private var settingsFormBody: some View {
            VStack(alignment:.leading,spacing:8) {
                Label("指定出口 IPv4",systemImage:"network").font(.headline)
                TextField("输入已确认的公网 IPv4 地址",text:$ip).textFieldStyle(.roundedBorder)
                    .controlSize(.large).font(.system(size:14,design:.monospaced)).disabled(working || updateBusy)
                    .onChange(of:ip) { _,_ in error=""; notice="" }
                Text("保存前向 AWS 和 Cloudflare 核对当前出口。请使用你已确认的地址。此设置不会切换代理。")
                    .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).lineSpacing(3)
            }
            if (try? Target.locate()) == nil {
                HStack {
                    Text("尚未在应用程序中找到 Claude 桌面版。").font(.callout)
                    Spacer()
                    Link("官方下载",destination:URL(string:"https://claude.com/download")!)
                }.padding(11).background(accent.opacity(0.10),in:RoundedRectangle(cornerRadius:10))
            }
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Label("Claude Code",systemImage:"terminal").font(.headline)
                    Button("文件授权…") {
                        if let nav = onNavigateTab { cancelCLIUpdate(); nav(.files) }
                        else { showAccess = true }
                    }.buttonStyle(.link).font(.callout).disabled(updateBusy)
                    Spacer()
                    if available.isEmpty {
                        Text("未安装").foregroundStyle(.secondary).font(.callout)
                    } else if connected {
                        Text(currentGate ? "● 已替换 · \(current ?? choice)" : "● 入口待更新")
                            .foregroundStyle(currentGate ? okGreen : .orange)
                            .font(.callout.weight(.semibold))
                    } else {
                        Text("未接管（原版）").foregroundStyle(.orange).font(.callout.weight(.medium))
                    }
                }
                if available.isEmpty {
                    Text("未发现原生 CLI（~/.local/share/claude/versions/）。可以只使用桌面版，安装官方 Claude Code 后再一键替换。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                } else if previous == nil {
                    HStack {
                        Toggle("保存时自动替换默认 claude 命令（推荐）",isOn:$bind)
                            .toggleStyle(.checkbox)
                            .font(.system(size:13,weight:.medium))
                        Spacer()
                        if available.count > 1 {
                            Picker("",selection:$choice) {
                                ForEach(available,id:\.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width:116).disabled(!bind)
                        } else {
                            Text(choice).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal,10).padding(.vertical,8)
                    .background((bind ? okGreen : Color.secondary).opacity(0.12),in:RoundedRectangle(cornerRadius:8))
                    Text(bind ? "点下方「验证并保存」后自动备份原命令并替换 ~/.local/bin/claude。终端直接输 claude、Liming Code 保持默认即可受保护运行，随时可在设置中一键还原。"
                              : "不勾选则保留系统原有的 claude 命令不变，之后也可随时打开设置点击「一键替换」。")
                        .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
                } else if !connected {
                    if available.count > 1 {
                        HStack {
                            Text("选择要保护的官方版本").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Picker("版本",selection:$choice) {
                                ForEach(available,id:\.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width:124)
                        }
                    } else {
                        HStack {
                            Text("检测到官方版本  \(choice)").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Text("~/.local/bin/claude").font(.system(size:12,design:.monospaced)).foregroundStyle(.secondary)
                        }
                    }
                    ProminentActionButton(
                        title: "一键替换默认 claude 命令",
                        icon: "checkmark.shield.fill",
                        fill: okGreen,
                        disabled: working
                    ) { replaceNow() }
                    Text("自动备份原命令并接管 ~/.local/bin/claude。替换后终端直接输 claude、Liming Code 无需填写路径即可生效，随时可一键还原。")
                        .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
                } else {
                    HStack {
                        Label(CodeProfile.name,systemImage:"folder")
                        Spacer()
                        Button("复制资料路径") {
                            let pasteboard=NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(CodeProfile.url.path,forType:.string)
                        }.buttonStyle(.link).help(CodeProfile.url.path)
                    }.font(.callout)
                    HStack {
                        Text("已接管入口").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Text("~/.local/bin/claude").textSelection(.enabled)
                            .font(.system(size:12,design:.monospaced)).foregroundStyle(.secondary)
                    }
                    if !currentGate {
                        HStack {
                            Text("检测到新版保护组件").font(.callout).foregroundStyle(.orange)
                            Spacer()
                            Button("更新保护入口") { replaceNow() }
                                .buttonStyle(.borderedProminent).tint(okGreen)
                                .disabled(updateBusy)
                        }
                    }
                    HStack(spacing: 8) {
                        if available.count > 1 {
                            Picker("",selection:$choice) {
                                ForEach(available,id:\.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width:112).disabled(updateBusy)
                            if currentGate && choice != current {
                                Button("切换 CLI 版本") { replaceNow() }
                                    .buttonStyle(.borderedProminent).tint(okGreen)
                                    .disabled(updateBusy)
                            }
                        } else {
                            Text("当前版本  \(current ?? choice)").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("检查 CLI 更新…") { startCLIUpdateCheck() }
                            .buttonStyle(.bordered)
                            .disabled(!currentGate || hasActiveSessions || updateBusy)
                    }
                    if hasActiveSessions {
                        Text("请先结束正在运行的 Claude Code 会话")
                            .font(.system(size:12)).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    }
                    switch updatePhase {
                    case .idle:
                        EmptyView()
                    case .checking(let step):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(step).font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("取消") { cancelCLIUpdate() }.buttonStyle(.bordered).controlSize(.small)
                        }
                    case .upToDate(let v):
                        Text("已是最新版本 \(v)")
                            .font(.callout).foregroundStyle(okGreen).fixedSize(horizontal:false,vertical:true)
                    case .found(let found):
                        VStack(alignment:.leading,spacing:8) {
                            Text("发现官方新版本 \(found.version)（签名已核验）")
                                .font(.callout.weight(.medium)).foregroundStyle(okGreen)
                                .fixedSize(horizontal:false,vertical:true)
                            HStack {
                                Button("取消") { cancelCLIUpdate() }.buttonStyle(.bordered)
                                Spacer()
                                Button("切换到 \(found.version) 并接管") { applyCLIUpdate(found) }
                                    .buttonStyle(.borderedProminent).tint(okGreen)
                                    .disabled(hasActiveSessions || working)
                            }
                        }
                        .padding(10)
                        .background(okGreen.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
                    case .applying(let v):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("正在切换到 \(v) 并接管…").font(.callout).foregroundStyle(.secondary)
                        }
                    case .failed(let msg):
                        Text(msg).font(.callout).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)
                    }
                    ProminentActionButton(
                        title: "一键还原为原版 claude…",
                        icon: "arrow.uturn.backward.circle.fill",
                        fill: restoreRed,
                        disabled: working || updateBusy
                    ) {
                        error = ""; notice = ""
                        confirmRestore = true
                    }
                    Text("终端输 claude 与Liming Code 默认调用均自动经过出口核验、环境清洗和文件沙盒，无需在Liming Code 中另填二进制路径。")
                        .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).lineSpacing(2)
                }
            }.padding(14).background(Color.secondary.opacity(0.08),in:RoundedRectangle(cornerRadius:12)).disabled(working)
            if !error.isEmpty {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal:false,vertical:true)
            } else if !notice.isEmpty {
                Text(notice).foregroundStyle(okGreen).font(.callout).fixedSize(horizontal:false,vertical:true)
            }
    }
    private func startCLIUpdateCheck() {
        hasActiveSessions = Self.detectActiveSessions()
        guard !working, !updateBusy, currentGate, !hasActiveSessions else { return }
        cancelCLIUpdate()
        error = ""
        notice = ""
        updatePhase = .checking("正在核验出口…")
        updateTask = Task { @MainActor in
            defer { updateTask = nil }
            do {
                let outcome = try await CLIUpdate.check { step in
                    Task { @MainActor in
                        if case .checking = updatePhase {
                            updatePhase = .checking(step)
                        }
                    }
                }
                guard !Task.isCancelled else {
                    if case .newer(let found) = outcome { CLIUpdate.discard(found) }
                    updatePhase = .idle
                    return
                }
                switch outcome {
                case .upToDate(let v):
                    updatePhase = .upToDate(v)
                case .newer(let found):
                    hasActiveSessions = Self.detectActiveSessions()
                    updatePhase = .found(found)
                }
            } catch is CancellationError {
                updatePhase = .idle
            } catch {
                guard !Task.isCancelled else { updatePhase = .idle; return }
                hasActiveSessions = Self.detectActiveSessions()
                updatePhase = .failed((error as? Issue)?.message ?? "检查 CLI 更新失败，请稍后重试。")
            }
        }
    }
    private func applyCLIUpdate(_ found: CLIUpdate.Found) {
        hasActiveSessions = Self.detectActiveSessions()
        guard !working, !updateBusy, !hasActiveSessions else { return }
        error = ""
        notice = ""
        updatePhase = .applying(found.version)
        updateTask = Task { @MainActor in
            defer { updateTask = nil }
            do {
                let newVersion = try await CLIUpdate.apply(found)
                cliMutated = true
                refreshCLIState()
                updatePhase = .idle
                notice = "已切换到官方版本 \(newVersion) 并保持接管。"
            } catch is CancellationError {
                CLIUpdate.discard(found)
                updatePhase = .idle
            } catch {
                CLIUpdate.discard(found)
                hasActiveSessions = Self.detectActiveSessions()
                updatePhase = .failed((error as? Issue)?.message ?? "切换 CLI 版本失败，请重试。")
            }
        }
    }
    private func replaceNow() {
        let address = ip.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !working, !updateBusy, isIPv4(address) else { error = "请先在上方输入有效的出口 IPv4 地址。"; return }
        cancelCLIUpdate()
        working = true
        error = ""
        notice = ""
        Task { @MainActor in
            defer { working = false }
            do {
                try await CheckProcess.worker { [choice] in try Install.validateChoice(choice) }
                let currentPolicy = try? Policy.read()
                if currentPolicy?.expectedIPv4 != address {
                    try await Install.commit(ip: address, previous: currentPolicy)
                }
                try await CheckProcess.worker { [choice] in try Install.bind(choice) }
                cliMutated = true
                refreshCLIState()
                notice = "已替换 ~/.local/bin/claude，终端与Liming Code 已自动生效。"
            } catch {
                self.error = (error as? Issue)?.message ?? "替换失败，请检查目录权限后重试。"
            }
        }
    }
    private func restoreNow() {
        guard !working, !updateBusy else { return }
        cancelCLIUpdate()
        working = true
        error = ""
        notice = ""
        Task { @MainActor in
            defer { working = false }
            do {
                let msg = try await CheckProcess.worker { try Install.restore() }
                cliMutated = true
                refreshCLIState()
                notice = msg
            } catch {
                self.error = (error as? Issue)?.message ?? "还原失败，请检查是否有正在运行的会话。"
            }
        }
    }
    private func submit() {
        let address=ip.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !working, !updateBusy, isIPv4(address) else {error="请输入完整的 IPv4 地址。";return}
        cancelCLIUpdate()
        working=true
        error=""
        notice=""
        Task { @MainActor in
            defer {working=false}
            var saved = false
            do {
                let shouldBind = (previous == nil && bind) || (previous != nil && connected && (!currentGate || choice != current))
                if shouldBind { try await CheckProcess.worker { [choice] in try Install.validateChoice(choice) } }
                let initial = bindingOnly ? try Policy.read() : previous
                try await Install.commit(ip:address,previous:initial)
                saved = true
                if shouldBind { try await CheckProcess.worker { [choice] in try Install.bind(choice) } }
                onClose(true)
            } catch {
                if saved { bindingOnly=true }
                self.error=(saved ? "出口已保存。命令行替换失败。 " : "") + ((error as? Issue)?.message ?? "请检查网络和当前用户的目录权限，再重试。")
            }
        }
    }
}
