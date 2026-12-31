import SwiftUI
import AppKit

struct StandaloneFixedSize: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.fixedSize()
        } else {
            content
        }
    }
}

struct AccessView: View {
    let embedded: Bool
    let onBusyChange: (Bool) -> Void
    let onClose: ()->Void
    private let original: FilePolicy?
    @State private var policy: FilePolicy
    @State private var error: String
    @State private var confirmOff = false
    @State private var saving = false
    private let accent=Color(red:0.76,green:0.33,blue:0.19)
    init(embedded: Bool = false, onBusyChange: @escaping (Bool) -> Void = { _ in }, onClose:@escaping ()->Void) {
        self.embedded = embedded
        self.onBusyChange = onBusyChange
        self.onClose=onClose
        original=try? FilePolicy.load()
        _policy=State(initialValue:original ?? FilePolicy())
        _error=State(initialValue:original == nil ? FilePolicy.bad.message : "")
    }
    @MainActor private func select(_ once:Bool) {
        let panel=NSOpenPanel()
        panel.title = once ? "选择本次启动的项目目录" : "选择要授权的文件夹"
        panel.prompt = once ? "仅授权一次" : "添加"
        panel.canChooseFiles=false
        panel.canChooseDirectories=true
        panel.allowsMultipleSelection = !once
        panel.resolvesAliases=true
        guard panel.runModal() == .OK else {return}
        do {
            var updated=policy
            updated.folders.removeAll{!$0.active(Date())}
            for url in panel.urls { updated.folders.append(try FolderGrant(url,once:once)) }
            try updated.validate()
            policy=updated
            error=""
        } catch {self.error=(error as? Issue)?.message ?? "无法添加该文件夹。"}
    }
    private func commit() {
        guard let original, !saving else {return}
        saving=true
        onBusyChange(true)
        Task { @MainActor in
            defer { saving=false; onBusyChange(false) }
            do {
                try await CheckProcess.worker { [policy] in
                    if policy.mode != .normal && Install.configured() {
                        let bin=versions.appendingPathComponent(try selectedVersion())
                        let plan=try SandboxPlan(policy:policy,bin:bin,eligible:false)
                        try plan.preflight(bin)
                    }
                    try policy.save(replacing:original)
                }
                onClose()
            } catch {self.error=(error as? Issue)?.message ?? "保存失败，现有权限未改变。"}
        }
    }
    private var note:String {
        switch policy.mode {
        case .normal: return "关闭额外文件限制。Claude Code 将使用当前账号原有的文件权限。启动检查仍会执行。"
        case .protected: return "限制用户目录、挂载卷与系统临时目录，按下方清单放行。未授权的启动目录只允许列出这一层的名称，内容仍受限。"
        case .strict: return "仅允许授权目录、Code US Profile、必要的系统路径和临时文件。请先授权工作目录，否则命令可能无法启动。"
        }
    }
    @ViewBuilder private func row(_ folder:FolderGrant)->some View {
        HStack(spacing:10) {
            Image(systemName:folder.temporary ? "clock" : "folder").foregroundStyle(accent).font(.system(size:16))
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:6) {
                    Text(URL(fileURLWithPath:folder.path).lastPathComponent).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    if let until=folder.expires {
                        Text(folder.active(Date()) ? "一次 · \(until.formatted(date:.omitted,time:.shortened)) 前" : "已过期")
                            .font(.system(size:10,weight:.medium)).foregroundStyle(.orange).fixedSize()
                    }
                }
                Text((folder.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    .font(.system(size:11)).foregroundStyle(.secondary).help(folder.path)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Picker("权限",selection:Binding(get:{folder.write},set:{ value in
                if let i=policy.folders.firstIndex(where:{$0.id==folder.id}) {policy.folders[i].write=value}
            })) {
                Text("只读").tag(false)
                Text("读写").tag(true)
            }.labelsHidden().frame(width:80)
            Button {policy.folders.removeAll{$0.id==folder.id}; error=""} label:{
                Image(systemName:"minus.circle").font(.system(size:15))
            }.buttonStyle(.plain).foregroundStyle(.secondary).help("移除授权").accessibilityLabel("移除授权")
        }.padding(.horizontal,12).frame(height:52)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            if !embedded {
                HStack(spacing:12) {
                    Image(systemName:"folder.badge.gearshape").font(.system(size:27)).foregroundStyle(accent)
                    VStack(alignment:.leading,spacing:3) {
                        Text("Claude Code 文件授权").font(.system(size:19,weight:.semibold))
                        Text("适用于经防护入口启动的 CLI 及其子进程").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(appVersion).font(.callout).foregroundStyle(.secondary)
                }
            }
            Picker("模式",selection:$policy.mode){
                ForEach(FileMode.allCases,id:\.rawValue){mode in Text(mode.title).tag(mode)}
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large).frame(maxWidth:.infinity)
            Text(note).font(.system(size:12)).lineSpacing(3).foregroundStyle(policy.mode == .normal ? Color.orange : Color.secondary)
                .fixedSize(horizontal:false,vertical:true).frame(minHeight:36,alignment:.topLeading)
            HStack {
                Text("已选文件夹").font(.headline)
                Spacer()
                Button("仅一次…"){select(true)}.disabled(policy.mode == .normal)
                Button {select(false)} label:{Label("添加文件夹…",systemImage:"plus")}.disabled(policy.mode == .normal)
            }
            Group {
                if policy.folders.isEmpty {
                    VStack(spacing:8) {
                        Image(systemName:"folder.badge.plus").font(.system(size:26)).foregroundStyle(.secondary)
                        Text("还没有授权文件夹").font(.system(size:13,weight:.medium))
                        Text("新授权默认只读，编辑项目时可改为读写。").font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    ScrollView {
                        VStack(spacing:0) {
                            ForEach(policy.folders){folder in
                                row(folder)
                                if folder.id != policy.folders.last?.id {Divider().padding(.horizontal,10)}
                            }
                        }
                    }
                }
            }.frame(minHeight: 140, maxHeight: embedded ? .infinity : 163)
            .background(Color.secondary.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
            VStack(alignment:.leading,spacing:6){
                Label("仅一次授权在 15 分钟内有效，由该目录或子目录中下一次符合条件的 CLI 启动使用。后台调用也可能使用它。",systemImage:"clock")
                Label("保存和撤销只影响新进程。要收回已运行会话的权限，请先结束该会话及其子进程。",systemImage:"arrow.clockwise")
                Label("桌面版、Liming Code 自身和远程任务不受此处控制。服务器继续使用科研工作台的独立授权。",systemImage:"desktopcomputer")
            }.font(.system(size:11.5)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if error.isEmpty {
                    Text("Code US Profile 始终可读写").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2).help(error)
                }
                Spacer()
                Button(embedded ? "返回总览" : "取消"){onClose()}.keyboardShortcut(.cancelAction)
                Button("保存授权") {
                    if policy.mode == .normal && original?.mode != .normal {confirmOff=true}
                    else {commit()}
                }.buttonStyle(.borderedProminent).tint(accent).keyboardShortcut(.defaultAction).disabled(original==nil)
            }.controlSize(.large)
        }
        .padding(embedded ? 18 : 22)
        .frame(width: embedded ? nil : 524, alignment: .topLeading)
        .frame(
            maxWidth: embedded ? .infinity : nil,
            maxHeight: embedded ? .infinity : nil,
            alignment: .topLeading
        )
        .modifier(StandaloneFixedSize(enabled: !embedded))
        .background(Color(nsColor:.windowBackgroundColor))
        .onDisappear { onBusyChange(false) }
        .disabled(saving).interactiveDismissDisabled(saving)
        .alert("关闭 CLI 文件保护？",isPresented:$confirmOff) {
            Button("取消",role:.cancel){}
            Button("关闭保护",role:.destructive){commit()}
        } message: {Text("新启动的 Claude Code 将恢复本机账号的文件权限。临时授权会清除，长期授权会保留。")}
    }
}
