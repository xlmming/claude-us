import AppKit
import SwiftUI

enum AppTab: String, CaseIterable, Identifiable {
    case overview, files, updates, settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "总览"
        case .files: return "文件授权"
        case .updates: return "软件更新"
        case .settings: return "设置"
        }
    }
    var icon: String {
        switch self {
        case .overview: return "shield.lefthalf.filled"
        case .files: return "folder.badge.gearshape"
        case .updates: return "arrow.down.circle"
        case .settings: return "gearshape"
        }
    }
}

enum MainWindowLayout {
    static let width: CGFloat = 480
    static let height: CGFloat = 600
}

@MainActor final class WindowState: ObservableObject {
    @Published var activeTab: AppTab = .overview
    @Published var firstRun: Bool = false
    @Published var tabLocked: Bool = false
    @Published var settingsPolicy: Policy? = nil
    @Published var filesSeed: Int = 0
    @Published var updatesSeed: Int = 0
    @Published var settingsSeed: Int = 0

    var onSelectTab: (AppTab) -> Void = { _ in }
    var onFilesClosed: () -> Void = {}
    var onUpdatesClosed: () -> Void = {}
    var onSettingsClosed: (Bool) -> Void = { _ in }
}

final class MainWindow: NSWindow {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let onEscape {
            onEscape()
        } else {
            super.cancelOperation(sender)
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var model: Model
    @ObservedObject var state: WindowState
    var autoCheckUpdates: Bool = true
    private let rust = Color(red: 0.78, green: 0.34, blue: 0.21)

    var body: some View {
        Group {
            if state.firstRun {
                SettingsView(
                    previous: nil,
                    embedded: false,
                    onBusyChange: { state.tabLocked = $0 },
                    onClose: { saved in state.onSettingsClosed(saved) }
                )
                .id(state.settingsSeed)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "globe.americas.fill")
                                .foregroundStyle(rust)
                                .font(.system(size: 19))
                            Text("Claude US")
                                .font(.system(size: 17, weight: .semibold))
                            Text(appVersion)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Circle()
                                .fill((model.codeStage.issue ? model.codeStage : model.stage).tint)
                                .frame(width: 7, height: 7)
                            Text(model.codeStage.issue ? "CLI \(model.codeStage.name)" : model.stage.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 4) {
                            ForEach(AppTab.allCases) { tab in
                                let selected = state.activeTab == tab
                                Button {
                                    state.onSelectTab(tab)
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: tab.icon)
                                            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                            .foregroundStyle(selected ? rust : .secondary)
                                        Text(tab.title)
                                            .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? .primary : .secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(selected ? Color.primary.opacity(0.12) : Color.clear, lineWidth: 1)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .focusEffectDisabled()
                                .disabled(state.tabLocked || model.stage == .starting || (tab == .settings && model.busy))
                            }
                        }
                        .padding(3)
                        .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
                    .padding(.bottom, 12)

                    Divider()

                    Group {
                        switch state.activeTab {
                        case .overview:
                            PanelView(model: model, embedded: true)
                        case .files:
                            AccessView(
                                embedded: true,
                                onBusyChange: { state.tabLocked = $0 },
                                onClose: { state.onFilesClosed() }
                            )
                            .id(state.filesSeed)
                        case .updates:
                            UpdateView(
                                autoCheck: autoCheckUpdates,
                                embedded: true,
                                onBusyChange: { state.tabLocked = $0 },
                                onClose: { state.onUpdatesClosed() }
                            )
                            .id(state.updatesSeed)
                        case .settings:
                            SettingsView(
                                previous: state.settingsPolicy,
                                embedded: true,
                                onBusyChange: { state.tabLocked = $0 },
                                onNavigateTab: { tab in state.onSelectTab(tab) },
                                onClose: { saved in state.onSettingsClosed(saved) }
                            )
                            .id(state.settingsSeed)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(width: MainWindowLayout.width, height: MainWindowLayout.height, alignment: .topLeading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
