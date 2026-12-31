import AppKit
import SwiftUI

enum Stage {
    case idle, checking, starting, live, warning, unverified, approval
    var busy: Bool { self == .checking || self == .starting }
    var issue: Bool { self == .warning || self == .unverified || self == .approval }
    var name: String {
        switch self {
        case .idle: return "待命"
        case .live: return "已核验"
        case .warning: return "异常"
        case .unverified: return "未经核验"
        case .approval: return "待确认"
        case .checking: return "核验中"
        case .starting: return "处理中"
        }
    }
    var tint: Color {
        switch self {
        case .warning: return .red
        case .unverified, .approval: return .orange
        case .starting, .checking: return Color(red:0.88,green:0.65,blue:0.08)
        case .live: return Color(red:0.05,green:0.60,blue:0.41)
        default: return .secondary
        }
    }
    var symbol: String {
        switch self {
        case .live: return "checkmark.shield.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .unverified: return "questionmark.diamond.fill"
        case .approval: return "arrow.triangle.2.circlepath"
        case .starting, .checking: return "clock"
        default: return "shield"
        }
    }
}
final class Model: ObservableObject {
    @Published var codeStage: Stage = .idle
    @Published var fileStatus = ""
    var manageFiles: () -> Void = {}
    @Published var codeStatus = "待命"
    @Published var entryDetail = ""
    @Published var entryFailed = false
    @Published var codeProfile = ""
    @Published var codeDetail = "正在核对 CLI 入口。"
    @Published var stage: Stage = .idle
    @Published var title = "桌面版待命"
    @Published var detail = "打开前检查官方签名和指定出口。"
    @Published var running = false
    @Published var canReopen = false
    @Published var flags: Flags?
    @Published var ip = (try? Policy.read().expectedIPv4) ?? "未设置"
    @Published var checked: Date?
    @Published var version = (try? Target.locate().version) ?? "未安装"
    @Published var approved: Target?
    @Published var probing = false
    @Published var networkError = false
    var busy: Bool { stage.busy || probing }
    var primary: String {
        if stage == .approval { return "确认版本并打开" }
        if running { return canReopen ? "安全重开…" : "显示窗口" }
        return "打开桌面版"
    }
    var settings: () -> Void = {}
    var updates: () -> Void = {}
    var action: () -> Void = {}
    var recheck: () -> Void = {}
    var showExisting: () -> Void = {}
    var close: () -> Void = {}
}
private let rust = Color(red:0.78,green:0.34,blue:0.21)
private struct StatusLine: View {
    let icon: String, key: String, value: String
    let ok: Bool?
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:icon).frame(width:19).foregroundStyle(.secondary)
            Text(key).font(.system(size:13))
            Spacer()
            Text(value).font(.system(size:13,weight:.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.84)
            Image(systemName:ok == true ? "checkmark.circle.fill" : ok == false ? "exclamationmark.circle.fill" : "circle.dashed")
                .foregroundStyle(ok == true ? Stage.live.tint : ok == false ? Color.orange : Color.secondary.opacity(0.55))
                .frame(width:15)
        }.frame(height:32)
    }
}
struct PanelView: View {
    @ObservedObject var model: Model
    var embedded: Bool = false
    private var time: String {
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_US_POSIX")
        f.dateFormat="HH:mm"
        f.timeZone=TimeZone(identifier:zone)
        return f.string(from:Date())
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            if !embedded {
                HStack(spacing:9) {
                    Image(systemName:"globe.americas.fill").foregroundStyle(rust).font(.system(size:22))
                    Text("Claude US").font(.system(size:19,weight:.semibold))
                    Text(appVersion).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer()
                    Button { model.updates() } label: {
                        Image(systemName:"arrow.down.circle").font(.system(size:15)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("软件更新（启动器与 CLI）").disabled(model.busy)
                    Button { model.settings() } label: {
                        Image(systemName:"gearshape").font(.system(size:15)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("出口和命令行设置").disabled(model.busy)
                    Button { model.close() } label: {
                        Image(systemName:"xmark.circle.fill").font(.system(size:17)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).help("收起到菜单栏")
                }
            }
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:8) {
                    Image(systemName:model.stage.symbol).foregroundStyle(model.stage.tint).font(.system(size:16))
                    Text(model.title).font(.system(size:15,weight:.semibold))
                    Spacer(minLength:2)
                    Text(model.version).font(.caption).foregroundStyle(.secondary)
                }
                Text(model.detail).font(.system(size:12)).foregroundStyle(.secondary)
                    .lineSpacing(2).fixedSize(horizontal:false,vertical:true)
                if model.canReopen && model.running {
                    Button("先查看桌面版窗口") { model.showExisting() }.buttonStyle(.link).font(.caption)
                }
            }.padding(13).frame(maxWidth:.infinity,alignment:.leading)
                .background(model.stage.tint.opacity(0.095),in:RoundedRectangle(cornerRadius:12))
            VStack(spacing:0) {
                StatusLine(icon:"network",key:"指定出口",value:model.ip,ok:model.networkError ? false : (model.checked != nil ? true : nil))
                Divider()
                TimelineView(.everyMinute) { _ in
                    StatusLine(icon:"clock",key:"纽约时区",value:"\(time)  New York",ok:model.flags?.timezone)
                }
                Divider()
                StatusLine(icon:"character.bubble",key:"启动语言",value:"English (US)",ok:model.flags?.language)
                Divider()
                StatusLine(icon:"folder",key:"桌面版目录",value:"US Profile",ok:model.flags?.directory)
            }.padding(.horizontal,3)
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:7) {
                    Image(systemName:"terminal").foregroundStyle(rust)
                    Text("Claude Code").font(.system(size:13,weight:.semibold))
                    Spacer(minLength:2)
                    Text(model.codeStatus).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.76)
                    Circle().fill(model.codeStage.tint).frame(width:8,height:8)
                }
                if !model.codeProfile.isEmpty {
                    Label(model.codeProfile,systemImage:"folder").font(.system(size:11.5,weight:.medium))
                        .foregroundStyle(.secondary).help("经本版入口启动时使用的用户资料。项目文件仍可共享。")
                }
                HStack {
                    Label(model.fileStatus,systemImage:"lock.doc").font(.system(size:11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("文件授权…"){model.manageFiles()}.font(.system(size:11.5,weight:.medium)).buttonStyle(.link)
                }
                Text(model.codeDetail).font(.system(size:11.5)).lineSpacing(2)
                    .foregroundStyle(model.codeStage.issue && !model.entryFailed ? model.codeStage.tint : .secondary)
                    .fixedSize(horizontal:false,vertical:true)
                if !model.entryDetail.isEmpty {
                    Text(model.entryDetail).font(.system(size:11.5)).lineSpacing(2)
                        .foregroundStyle(model.entryFailed ? Stage.warning.tint : .secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                .background(model.codeStage.tint.opacity(0.078),in:RoundedRectangle(cornerRadius:11))
            VStack(alignment:.leading,spacing:4) {
                if let time=model.checked {
                    Text("两站出口核验通过 · \(time.formatted(date:.omitted,time:.standard))（本机）")
                        .font(.system(size:11,weight:.medium))
                }
                Text("运行中约每 60 秒复查，异常时只提醒。核验范围为探测请求与启动参数，不拦截应用流量。")
                    .font(.system(size:11.5)).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            }.foregroundStyle(.secondary)
            if embedded {
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing:10) {
                Button("退出启动器") { NSApp.terminate(nil) }.buttonStyle(.plain)
                    .foregroundStyle(.secondary).disabled(model.stage == .starting)
                Spacer()
                Button(model.probing ? "核验中…" : "重新检查") { model.recheck() }
                    .controlSize(.large).disabled(model.busy)
                Button(model.primary) { model.action() }.buttonStyle(.borderedProminent)
                    .tint(rust).controlSize(.large).disabled(model.busy)
            }
        }
        .padding(embedded ? 18 : 19)
        .frame(
            width: embedded ? nil : 420,
            alignment: .topLeading
        )
        .frame(
            maxWidth: embedded ? .infinity : nil,
            maxHeight: embedded ? .infinity : nil,
            alignment: .topLeading
        )
        .background(Color(nsColor:.windowBackgroundColor))
    }
}
