import AppKit
import SwiftUI
import Network
import SystemConfiguration

@MainActor final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    private let windowState = WindowState()
    private let code = CodeMonitor()
    private var button: NSStatusItem!
    private var mainWindow: MainWindow!
    private var autoDismissOnBlur = false
    private var userDetached = false
    private var programmaticMove = false
    private var lastAnchorTopLeft: NSPoint?

    private func selectTab(_ tab: AppTab, present: Bool = false, anchorToStatusItem: Bool = false) {
        if windowState.firstRun && tab != .settings { return }
        if windowState.tabLocked || model.stage == .starting { return }
        if tab == .settings && model.busy { return }
        switch tab {
        case .overview:
            windowState.activeTab = .overview
            mainWindow?.makeFirstResponder(nil)
            cli = code.read(force: true)
            renderCLI()
            checkLocal()
            if !userDetached { autoDismissOnBlur = true }
        case .files:
            windowState.filesSeed += 1
            windowState.activeTab = .files
            mainWindow?.makeFirstResponder(nil)
            autoDismissOnBlur = false
        case .updates:
            windowState.updatesSeed += 1
            windowState.activeTab = .updates
            mainWindow?.makeFirstResponder(nil)
            autoDismissOnBlur = false
        case .settings:
            windowState.settingsPolicy = try? Policy.read()
            windowState.firstRun = (windowState.settingsPolicy == nil)
            windowState.settingsSeed += 1
            windowState.activeTab = .settings
            autoDismissOnBlur = false
        }
        syncWindowSize()
        if present {
            presentMainWindow(anchorToStatusItem: anchorToStatusItem && !windowState.firstRun && tab == .overview)
        }
    }

    private func showFiles() { selectTab(.files, present: true) }
    private func showSettings() { selectTab(.settings, present: true) }
    private func showUpdates() { selectTab(.updates, present: true) }

    private func hideMainWindow() {
        guard mainWindow != nil else { return }
        if windowState.firstRun { return }
        mainWindow.orderOut(nil)
        autoDismissOnBlur = false
        userDetached = false
        lastAnchorTopLeft = nil
        if windowState.activeTab != .overview {
            windowState.activeTab = .overview
        }
    }

    private func handleEscape() {
        guard !windowState.firstRun, !windowState.tabLocked, !confirming,
              mainWindow.attachedSheet == nil, model.stage != .starting else { return }
        if windowState.activeTab != .overview {
            selectTab(.overview)
        } else {
            hideMainWindow()
        }
    }

    @objc private func openUpdatesMenu() { showUpdates() }
    @objc private func openSettingsMenu() { showSettings() }
    @objc private func closeWindowMenu() {
        if windowState.firstRun { NSApp.terminate(nil); return }
        guard !windowState.tabLocked, model.stage != .starting else { return }
        hideMainWindow()
    }
    private func makeEditMenu() {
        let m=NSMenu()
        let appMenu=NSMenu()
        appMenu.addItem(withTitle:"设置…",action:#selector(openSettingsMenu),keyEquivalent:",")
        appMenu.addItem(withTitle:"检查软件更新…",action:#selector(openUpdatesMenu),keyEquivalent:"u")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle:"关闭窗口",action:#selector(closeWindowMenu),keyEquivalent:"w")
        appMenu.addItem(withTitle:"退出 Claude US",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        m.addItem(withTitle:"Claude US",action:nil,keyEquivalent:"").submenu=appMenu
        let edit=NSMenu(title:"编辑")
        for (title,key,command) in [("剪切","x","cut:"),("复制","c","copy:"),("粘贴","v","paste:"),("全选","a","selectAll:")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(command),keyEquivalent:key)
        }
        m.addItem(withTitle:"编辑",action:nil,keyEquivalent:"").submenu=edit
        NSApp.mainMenu=m
    }
    private let pathWatcher = NWPathMonitor()
    private var lastPath: NWPath?
    private var lastRoute = routeKey()
    private var appsObserver:NSKeyValueObservation?
    private var store: SCDynamicStore?
    private var lastApps: Set<String> = []
    private var localTimer: Timer?
    private var lastLocalFull: ContinuousClock.Instant = .now
    private var revision = 0
    private var managed: NSRunningApplication?
    private var instance: String?
    private var managedTarget: Target?
    private var checking: Task<Void,Never>?
    private var retry: Task<Void,Never>?
    private var poll: Timer?
    private var lastProbeStart: ContinuousClock.Instant?
    private var lastAlert = ""
    private var lastCLIAlert = ""
    private var observedPolicy = try? Policy.read()
    private var cli = CLIState()
    private var cliFailure: String?
    private var cliOK: Date?
    private var confirming = false
    private var environmentChangedWhileOpening = false
    private var watching: Bool { !liveApps.isEmpty || cli.sessions.active > 0 }
    private func identities(_ apps:[NSRunningApplication]) -> Set<String> {
        Set(apps.map {processStamp($0.processIdentifier) ?? "unknown-\($0.processIdentifier)"})
    }
    private func isOurs(_ app:NSRunningApplication) -> Bool {
        guard let managed, !managed.isTerminated, let instance else {return false}
        return managed == app && instance == processStamp(app.processIdentifier)
    }
    private var liveApps: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        makeEditMenu()
        button = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        button.button?.target = self
        button.button?.action = #selector(toggle)
        mainWindow = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: MainWindowLayout.width, height: MainWindowLayout.height),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        mainWindow.title = "Claude US"
        mainWindow.titleVisibility = .hidden
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.isMovableByWindowBackground = true
        mainWindow.isReleasedWhenClosed = false
        mainWindow.hidesOnDeactivate = false
        mainWindow.level = .normal
        mainWindow.collectionBehavior = [.moveToActiveSpace]
        mainWindow.delegate = self
        mainWindow.onEscape = { [weak self] in self?.handleEscape() }
        windowState.onSelectTab = { [weak self] tab in self?.selectTab(tab) }
        windowState.onFilesClosed = { [weak self] in self?.selectTab(.overview) }
        windowState.onUpdatesClosed = { [weak self] in self?.selectTab(.overview) }
        windowState.onSettingsClosed = { [weak self] saved in
            guard let self else { return }
            guard let p = try? Policy.read() else { NSApp.terminate(nil); return }
            self.windowState.firstRun = false
            self.windowState.settingsPolicy = p
            self.windowState.activeTab = .overview
            self.mainWindow.makeFirstResponder(nil)
            self.syncWindowSize()
            if saved || self.observedPolicy != p {
                self.observedPolicy = p
                self.model.ip = p.expectedIPv4
                self.check(start: false, manual: true)
            } else {
                self.cli = self.code.read(force: true)
                self.renderCLI()
                self.checkLocal()
            }
        }
        let host = NSHostingView(rootView: MainWindowView(model: model, state: windowState))
        mainWindow.contentView = host
        model.manageFiles = { [weak self] in self?.showFiles() }
        model.settings = { [weak self] in self?.showSettings() }
        model.updates = { [weak self] in self?.showUpdates() }
        model.close = { [weak self] in self?.hideMainWindow() }
        model.recheck = { [weak self] in self?.check(start:false, manual:true) }
        model.action = { [weak self] in self?.userAction() }
        model.showExisting = { [weak self] in
            guard let self, let app = self.liveApps.first else { return }
            self.hideMainWindow()
            app.activate(options: [.activateAllWindows])
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidResignActive),
            name: NSApplication.didResignActiveNotification, object: nil
        )
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self,selector:#selector(changed(_:)),name:NSWorkspace.didLaunchApplicationNotification,object:nil)
        nc.addObserver(self,selector:#selector(changed(_:)),name:NSWorkspace.didTerminateApplicationNotification,object:nil)
        nc.addObserver(self,selector:#selector(woke),name:NSWorkspace.didWakeNotification,object:nil)
        // Accessory apps can miss launch/termination notifications during updates.
        appsObserver=NSWorkspace.shared.observe(\.runningApplications,options:[]) { [weak self] _,_ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.stage != .starting, self.identities(self.liveApps) != self.lastApps else {return}
                self.checkLocal()
            }
        }
        pathWatcher.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { [weak self] in
                guard let self else {return}
                let prior = self.lastPath
                self.lastPath = path
                if self.lastRoute != routeKey() || (prior != nil && prior != path) { self.networkChanged() }
            }
        }
        pathWatcher.start(queue:DispatchQueue(label:"local.claudeus.path"))
        watchSystemSettings()
        poll = Timer.scheduledTimer(timeInterval:60,target:self,selector:#selector(scheduled),userInfo:nil,repeats:true)
        poll?.tolerance = 1
        localTimer = Timer.scheduledTimer(timeInterval:3,target:self,selector:#selector(localTick),userInfo:nil,repeats:true)
        localTimer?.tolerance = 0.4
        lastApps = identities(liveApps)
        model.running = !lastApps.isEmpty
        cli = code.read()
        renderCLI()
        if observedPolicy == nil || CommandLine.arguments.contains("--settings") {
            showSettings()
            if observedPolicy != nil && watching { check(start:false) }
        } else if CommandLine.arguments.contains("--watch-only") || CommandLine.arguments.contains("--status-only") {
            if watching { check(start:false) } else { standby() }
            if CommandLine.arguments.contains("--status-only") { display() }
        } else { check(start:false,manual:true) }
    }
    private func watchSystemSettings() {
        // Main queue only. checkLocal also compares the route if observing fails.
        guard let s = SCDynamicStoreCreate(nil,"Claude US 3" as CFString,{ _,_,_ in
            DispatchQueue.main.async {
                guard let controller = NSApp.delegate as? Controller else {return}
                controller.networkChanged()
            }
        },nil) else { return }
        let patterns = ["State:/Network/Interface/.*/IPv[46]","State:/Network/Service/.*/Proxies","Setup:/Network/Service/.*/Proxies"]
        if SCDynamicStoreSetNotificationKeys(s,monitoredKeys as CFArray,patterns as CFArray),
           SCDynamicStoreSetDispatchQueue(s,DispatchQueue.main) { store=s }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool) -> Bool {
        if windowState.firstRun {
            presentMainWindow(anchorToStatusItem: false)
            return true
        }
        checkLocal()
        presentMainWindow(anchorToStatusItem: false)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { false }
    func applicationWillTerminate(_ n:Notification) {
        if let store { SCDynamicStoreSetDispatchQueue(store,nil) }
        appsObserver?.invalidate()
        pathWatcher.cancel()
        checking?.cancel()
        retry?.cancel()
        poll?.invalidate()
        localTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
    @objc private func appDidResignActive() {
        guard mainWindow != nil,
              mainWindow.isVisible,
              autoDismissOnBlur,
              !userDetached,
              windowState.activeTab == .overview,
              !windowState.firstRun,
              !windowState.tabLocked,
              !confirming,
              mainWindow.attachedSheet == nil,
              NSApp.modalWindow == nil,
              model.stage != .starting
        else { return }
        hideMainWindow()
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if windowState.firstRun {
            NSApp.terminate(nil)
            return false
        }
        if windowState.tabLocked || model.stage == .starting {
            return false
        }
        hideMainWindow()
        return false
    }
    func windowDidMove(_ notification: Notification) {
        guard !programmaticMove, mainWindow != nil, mainWindow.isVisible else { return }
        let topLeft = NSPoint(x: mainWindow.frame.minX, y: mainWindow.frame.maxY)
        if let anchor = lastAnchorTopLeft,
           abs(topLeft.x - anchor.x) < 2 && abs(topLeft.y - anchor.y) < 2 {
            return
        }
        lastAnchorTopLeft = topLeft
        userDetached = true
        autoDismissOnBlur = false
    }
    @objc private func toggle() {
        if windowState.firstRun {
            presentMainWindow(anchorToStatusItem: false)
            return
        }
        if mainWindow.isVisible && NSApp.isActive {
            if !windowState.tabLocked && model.stage != .starting {
                hideMainWindow()
            }
        } else if mainWindow.isVisible {
            presentMainWindow(anchorToStatusItem: false)
        } else {
            checkLocal()
            windowState.activeTab = .overview
            presentMainWindow(anchorToStatusItem: true)
        }
    }
    private func display() {
        presentMainWindow(anchorToStatusItem: true)
    }
    private func syncWindowSize() {
        guard mainWindow != nil else { return }
        programmaticMove = true
        defer { programmaticMove = false }
        let topLeft = NSPoint(x: mainWindow.frame.minX, y: mainWindow.frame.maxY)
        if windowState.firstRun {
            mainWindow.contentView?.layoutSubtreeIfNeeded()
            if let v = mainWindow.contentView {
                let sz = v.fittingSize
                mainWindow.setContentSize(NSSize(width: max(452, sz.width), height: max(440, sz.height)))
            }
        } else {
            mainWindow.setContentSize(NSSize(width: MainWindowLayout.width, height: MainWindowLayout.height))
        }
        if mainWindow.isVisible {
            mainWindow.setFrameTopLeftPoint(topLeft)
            lastAnchorTopLeft = NSPoint(x: mainWindow.frame.minX, y: mainWindow.frame.maxY)
        }
    }
    private func presentMainWindow(anchorToStatusItem: Bool) {
        guard !confirming else { return }
        let wasVisible = mainWindow.isVisible
        if !wasVisible {
            programmaticMove = true
            defer { programmaticMove = false }
            if windowState.firstRun {
                mainWindow.contentView?.layoutSubtreeIfNeeded()
                if let v = mainWindow.contentView {
                    let sz = v.fittingSize
                    mainWindow.setContentSize(NSSize(width: max(452, sz.width), height: max(440, sz.height)))
                }
            } else {
                mainWindow.setContentSize(NSSize(width: MainWindowLayout.width, height: MainWindowLayout.height))
            }
            if anchorToStatusItem && !windowState.firstRun,
               let b = button.button, let win = b.window, let screen = win.screen {
                let p = win.convertToScreen(b.convert(b.bounds, to: nil))
                let x = min(max(p.midX - mainWindow.frame.width / 2, screen.visibleFrame.minX + 8),
                            screen.visibleFrame.maxX - mainWindow.frame.width - 8)
                mainWindow.setFrameTopLeftPoint(NSPoint(x: x, y: min(screen.visibleFrame.maxY, p.minY) - 6))
                userDetached = false
                autoDismissOnBlur = (windowState.activeTab == .overview)
            } else {
                mainWindow.center()
                userDetached = true
                autoDismissOnBlur = false
            }
            lastAnchorTopLeft = NSPoint(x: mainWindow.frame.minX, y: mainWindow.frame.maxY)
        } else if !anchorToStatusItem {
            userDetached = true
            autoDismissOnBlur = false
        }
        if windowState.activeTab != .settings && !windowState.firstRun {
            mainWindow.makeFirstResponder(nil)
        }
        orderMainWindowFront()
    }
    private func orderMainWindowFront() {
        NSApp.activate(ignoringOtherApps: true)
        mainWindow.makeKeyAndOrderFront(nil)
    }
    private func refresh(show:Bool=false) {
        let useCLI = model.codeStage.issue || (model.stage == .idle && model.codeStage != .idle)
        let stage = useCLI ? model.codeStage : model.stage
        let title = useCLI ? "Claude Code · " + model.codeStatus : model.title
        let image=NSImage(systemSymbolName:stage.symbol,accessibilityDescription:title)
        image?.isTemplate=true
        button.button?.image=image
        button.button?.toolTip="Claude US " + appVersion + " · " + title
        if show {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.windowState.firstRun else { return }
                if !self.mainWindow.isVisible {
                    self.windowState.activeTab = .overview
                    self.presentMainWindow(anchorToStatusItem: true)
                }
            }
        }
    }
    private func update(_ stage:Stage,_ title:String,_ detail:String,show:Bool=false) {
        model.stage=stage
        model.title=title
        model.detail=detail
        let key = model.networkError ? "network" : title+detail
        let alert = stage.issue && lastAlert != key
        if stage.issue {lastAlert=key}
        if stage == .live || stage == .idle {lastAlert=""}
        refresh(show:show || alert)
    }
    private func renderCLI() {
        let s=cli
        let active=s.sessions.active
        let version=s.selected.map { $0 + " · " } ?? ""
        let extra=s.available.isEmpty ? "" : " · 待确认 \(s.available)"
        let connection=s.connection.isEmpty ? "本地入口" : s.connection
        var stage=Stage.idle
        var detail="未接管默认 claude。可在设置中一键替换。"
        if let warning=s.warning {
            stage = s.sessions.unverified > 0 ? .unverified : .warning
            detail=warning
        } else if s.needsCheck {
            if let failure=cliFailure {
                stage = .warning; detail=failure
            } else if model.probing {
                stage = .checking; detail="正在核对 CLI 入口、官方签名和出口。"
            } else if let date=cliOK, model.checked != nil {
                stage = active > 0 ? .live : .idle
                detail="\(connection) · 复查通过 \(date.formatted(date:.omitted,time:.standard))"
            } else if active > 0 {
                stage = .checking; detail="已识别入口，等待复查出口。"
            } else { detail="\(connection) · 每次启动前单独核验" }
        }
        // The independent menu probe never clears a failed launch record.
        // Use stable error text to avoid re-alerting on timestamps alone.
        let launchError = s.record?.error
        if launchError != nil && !stage.issue { stage = .warning }
        let label=version+(active > 0 ? "\(active) 个进程 · " : "")+stage.name+extra
        let key = s.warning ?? cliFailure ?? launchError ?? detail
        let show=stage.issue && key != lastCLIAlert
        if stage.issue {lastCLIAlert=key} else if !stage.busy {lastCLIAlert=""}
        if let record=s.record, record.error != nil || record.version == s.selected {
            let time=record.at.formatted(date:.abbreviated,time:.standard)
            if let error=record.error {
                model.entryDetail="上次入口检查未通过 · \(time)\n\(error)"
            } else {
                let retries=max(1,record.attempts ?? 1)-1
                let text=retries>0 ? "重试 \(retries) 次后通过" : "通过"
                model.entryDetail="上次入口检查\(text) · \(time)"
            }
        } else { model.entryDetail="" }
        model.entryFailed=launchError != nil
        model.codeStage=stage
        model.codeStatus=label
        if let access=s.access {
            let live=s.sessions.modes.sorted().joined(separator:"、")
            let count=access.folders.filter{$0.active(Date())}.count
            let text=access.mode == .normal ? "普通 · 保护已关" : "\(access.mode.title) · \(count) 个目录"
            model.fileStatus=live.isEmpty ? text : "运行中 · \(live)   下次 · \(access.mode.title)"
        } else {model.fileStatus = s.needsCheck ? "文件设置待核对" : "未接入 CLI"}
        model.codeDetail=detail
        model.codeProfile = s.selected != nil && s.warning == nil ? CodeProfile.name : ""
        refresh(show:show)
    }
    private func invalidate() {
        model.checked=nil
        model.flags=nil
        model.networkError=false
        model.approved=nil
        cliOK=nil
        cliFailure=nil
    }
    private func standby() {
        managed=nil; managedTarget=nil; instance=nil
        model.running=false; model.canReopen=false; model.flags=nil
        lastApps=[]
        update(.idle,"桌面版待命","默认不自动打开桌面版。如需使用请点击下方「打开桌面版」。")
    }
    private func stopChecks() {
        revision += 1
        retry?.cancel(); retry=nil
        checking?.cancel(); checking=nil
        model.probing=false
    }
    @objc private func changed(_ n:Notification) {
        guard let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier==bundleID, model.stage != .starting else {return}
        if n.name==NSWorkspace.didLaunchApplicationNotification && !isOurs(app) && identities(liveApps) != lastApps {
            stopChecks()
            invalidate()
            model.running=true
            model.canReopen=false
            update(.unverified,"桌面版未经核验","发现外部启动，可能来自更新。正在核对当前进程。")
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.15) { [weak self] in self?.checkLocal() }
    }
    @objc private func localTick() {
        if watching || model.busy || model.stage == .starting || mainWindow.isVisible || retry != nil {
            checkLocal()
            return
        }
        if lastLocalFull.duration(to: .now) < .seconds(12) { return }
        checkLocal()
    }
    @objc private func checkLocal() {
        lastLocalFull = .now
        let old=cli
        cli=code.read()
        let apps=liveApps
        let changed=identities(apps) != lastApps
        let policy=try? Policy.read()
        if lastRoute != routeKey() || observedPolicy != policy {
            networkChanged()
            return
        }
        if cli != old {
            // last.json is written for every entry (including --version).
            // History-only changes must not start a second network probe.
            if cli.sessions != old.sessions || cli.selected != old.selected || cli.error != old.error ||
                cli.connection != old.connection || cli.access != old.access {
                cliOK=nil; cliFailure=nil
            }
            renderCLI()
        }
        guard model.stage != .starting, !confirming else {return}
        if changed {
            lastApps=identities(apps)
            stopChecks(); invalidate()
            if apps.isEmpty { standby() }
            else { external(apps) }
            if watching { check(start:false) } else {renderCLI()}
        } else if model.stage == .live, let app=apps.first,
                  (!isOurs(app) || managedTarget != (try? Target.locate())) {
            stopChecks(); invalidate()
            external(apps)
            check(start:false)
        } else if !model.busy && retry == nil && (cli.sessions.active > 0 && cliOK == nil && cliFailure == nil && cli.warning == nil) {
            check(start:false)
        } else if !watching && !model.busy, let checked=model.checked, Date().timeIntervalSince(checked) >= 60 {
            model.checked=nil; cliOK=nil; renderCLI()
        }
    }
    @objc private func woke() { networkChanged() }
    @objc private func scheduled() {
        checkLocal()
        guard !model.busy, retry == nil, watching, !confirming else {return}
        // A manual or event-driven check may have just finished at this tick.
        if let last = lastProbeStart, last.duration(to:.now) < .seconds(4) { return }
        check(start:false)
    }
    private func networkChanged() {
        lastRoute=routeKey()
        observedPolicy=try? Policy.read()
        model.ip=observedPolicy?.expectedIPv4 ?? "未设置"
        invalidate()
        if model.stage == .starting {
            environmentChangedWhileOpening=true
            renderCLI()
            return
        }
        let interrupted=model.busy || model.stage == .approval
        stopChecks()
        guard watching else {
            if interrupted {
                update(.warning,"启动已暂停","网络或配置在检查期间变化。请重新检查后再打开。")
            } else {standby()}
            renderCLI()
            return
        }
        model.probing=true
        update(.checking,"网络变化 · 核验中","旧结果已失效，正在等待网络稳定。")
        renderCLI()
        let token=revision
        retry=Task { [weak self] in
            do {try await Task.sleep(nanoseconds:1_300_000_000)} catch {return}
            guard let self, token==self.revision else {return}
            self.retry=nil
            if self.watching {self.check(start:false)}
            else { self.model.probing=false; self.standby(); self.renderCLI() }
        }
    }
    private func external(_ apps:[NSRunningApplication]) {
        model.running=true
        model.canReopen=apps.count==1 && apps.first?.bundleURL?.standardizedFileURL.path == (try? Target.locate().url.path)
        model.flags=nil
        let detail = model.canReopen ? "此进程可能由更新或其他入口启动，未核验启动参数。请先保存工作，再选择安全重开。" : "请核对来源并自行退出多余实例，再从启动器打开。"
        update(.unverified,"桌面版未经核验",detail)
    }
    private func userAction() {
        guard !model.busy, !confirming else { return }
        if !liveApps.isEmpty {
            if model.canReopen { requestReopen() } else { model.showExisting() }
            return
        }
        guard (try? Policy.read()) != nil else {showSettings();return}
        let approval=model.stage == .approval ? model.approved : nil
        check(start:true,manual:true,consent:approval)
    }
    private func requestReopen() {
        let apps=liveApps
        guard apps.count==1, let app=apps.first, let stamp=processStamp(app.processIdentifier),
              let target=try? Target.locate(),app.bundleURL?.standardizedFileURL.path == target.url.path else {
            check(start:false,manual:true);return
        }
        confirming=true
        let note=NSAlert()
        note.messageText="已保存 Claude 桌面版里的工作吗？"
        note.informativeText="确认后会请求当前桌面版正常退出。只有完全退出、签名和出口检查通过后才会重新打开。版本变化时还需确认。不会强制退出，也不会关闭 Claude Code。"
        note.addButton(withTitle:"取消")
        note.addButton(withTitle:"已保存，退出并重开")
        NSApp.activate(ignoringOtherApps:true)
        let approved=note.runModal() == .alertSecondButtonReturn
        confirming=false
        guard approved else {checkLocal();return}
        beginReopen(app,stamp,target)
    }
    private func beginReopen(_ app:NSRunningApplication,_ stamp:String,_ target:Target) {
        guard !model.busy, !app.isTerminated, liveApps.count==1, liveApps.first==app,
              processStamp(app.processIdentifier)==stamp, app.bundleURL?.standardizedFileURL.path==target.url.path
        else {checkLocal();return}
        stopChecks();invalidate()
        model.canReopen=false
        environmentChangedWhileOpening=false
        let rev=revision
        let network=routeKey()
        update(.starting,"重开前核验中","先检查签名和出口。若未通过，将保留当前窗口。")
        checking=Task { [weak self] in
            guard let self else {return}
            do {
                let (verified,p)=try await preflight()
                try Task.checkCancellation()
                guard self.revision==rev, !self.environmentChangedWhileOpening, routeKey()==network, verified==target,
                      !app.isTerminated, self.liveApps.count==1, self.liveApps.first==app,
                      processStamp(app.processIdentifier)==stamp else {throw Issue("应用或网络已变化，重开已取消。")}
                self.update(.starting,"等待桌面版退出","请处理桌面版的保存提示。超时后将取消重开。")
                guard app.terminate() else {throw Issue("桌面版未接受退出请求，已取消重开。")}
                for _ in 0..<80 {
                    if app.isTerminated && self.liveApps.isEmpty {break}
                    try await Task.sleep(nanoseconds:250_000_000)
                }
                guard app.isTerminated && self.liveApps.isEmpty else {throw Issue("未确认桌面版已完全退出，已取消重开。")}
                guard !self.environmentChangedWhileOpening, routeKey()==network, try Policy.read()==p else {
                    throw Issue("退出期间网络或配置变化，请手动重新检查。")
                }
                self.standby()
                self.check(start:true,manual:true)
            } catch {
                guard !Task.isCancelled, rev==self.revision else {return}
                self.model.running = !self.liveApps.isEmpty
                self.model.canReopen = self.liveApps.count==1
                self.lastApps=self.identities(self.liveApps)
                self.update(.warning,"未能重开",(error as? Issue)?.message ?? "请确认应用与网络状态。",show:true)
                self.renderCLI()
            }
        }
    }
    // The GUI shares a *single* pair of fresh requests per round. CLI launches
    // always run their own gate; retries can only refresh status, never open an app.
    private func check(start:Bool,manual:Bool=false,consent:Target?=nil,attempt:Int=0) {
        guard model.stage != .starting else {return}
        lastProbeStart = .now
        stopChecks(); invalidate()
        let rev=revision
        let network=routeKey()
        cli=code.read(force:manual)
        let selected=cli.selected
        let apps=liveApps
        lastApps=identities(apps)
        model.running = !apps.isEmpty
        model.canReopen=false
        let wantsDesktop=start || model.running || (manual && (try? Target.locate()) != nil)
        observedPolicy=try? Policy.read()
        model.ip=observedPolicy?.expectedIPv4 ?? "未设置"
        model.probing=true
        let title=attempt>0 ? "出口复查中 · 第 \(attempt) 次重试" : "核验中"
        update(.checking,title,"正在检查签名并向 AWS 和 Cloudflare 核对出口。",show:manual)
        renderCLI()
        checking=Task { [weak self] in
            guard let self else { return }
            do {
                let policy=try Policy.read()
                let target=try? Target.locate()
                var desktopError:String?
                var codeError:String?
                async let probe: Void = checkIP(policy)
                if wantsDesktop {
                    do {
                        guard let target else {throw Issue("未找到可用的 Claude 桌面版。")}
                        try await CheckProcess.worker {try target.verify()}
                    } catch {desktopError=(error as? Issue)?.message ?? "桌面版签名未通过。"}
                }
                if let selected {
                    do {try await validateNative(selected)}
                    catch {codeError=(error as? Issue)?.message ?? "CLI 版本或签名未通过。"}
                }
                try await probe
                try Task.checkCancellation()
                guard self.revision==rev, routeKey()==network, try Policy.read()==policy else {
                    throw Issue("网络或配置变化，请重试。")
                }
                self.cli=self.code.read(force:true)
                if self.cli.selected != selected {codeError="CLI 版本已变化，请重新检查。"}
                self.cliFailure=codeError
                self.model.probing=false
                self.model.checked=Date()
                self.cliOK=(codeError==nil && selected != nil && self.cli.warning==nil) ? self.model.checked : nil
                self.renderCLI()
                self.model.running = !self.liveApps.isEmpty
                if let target {self.model.version=target.version}
                if let error=desktopError {
                    self.update(.warning,"桌面版未通过核验",error,show:manual)
                    return
                }
                if !self.liveApps.isEmpty {
                    guard wantsDesktop, let target, (try? Target.locate()) == target else {
                        self.external(self.liveApps);return
                    }
                    self.review(target,policy,manual:manual)
                    return
                }
                guard start, let target else {self.standby();return}
                var accepted=policy
                guard try Target.locate()==target, self.liveApps.isEmpty else {throw Issue("应用已变化，请重新检查。")}
                if target.identity != policy.approvedBuild {
                    guard consent==target else {
                        self.model.approved=target
                        let first=policy.approvedBuild=="unreviewed"
                        let old=policy.approvedBuild.split(separator:"/").first.map(String.init) ?? "未知"
                        self.update(.approval,first ? "确认首次打开" : "检测到桌面版更新",
                                    (first ? "" : "上次确认 \(old)。") + "签名已通过，请确认版本 \(target.version) 后继续。",show:true)
                        return
                    }
                    accepted.approvedBuild=target.identity
                    try accepted.save()
                    self.observedPolicy=accepted
                }
                try FileManager.default.createDirectory(at:profile,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                guard try profile.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else {throw Issue("请核对独立目录，启动已取消。")}
                try CodeProfile.prepare()
                try checkPath()
                guard self.revision==rev, network==routeKey(), try Target.locate()==target,
                      try Policy.read()==accepted, self.liveApps.isEmpty else { throw Issue("应用或设置变化，启动已取消。") }
                self.environmentChangedWhileOpening=false
                self.update(.starting,"正在打开桌面版","正在核对新进程与启动参数。")
                let requestTime = Date()
                let app=try await NSWorkspace.shared.openApplication(at:target.url,configuration:launchConfig())
                self.managed=app
                self.managedTarget=target
                self.instance=processStamp(app.processIdentifier)
                if let launch=app.launchDate, launch.timeIntervalSince(requestTime) < -0.05 { self.instance=nil }
                try await Task.sleep(nanoseconds:950_000_000)
                if self.environmentChangedWhileOpening || routeKey() != network || (try? Policy.read()) != accepted || (try? Target.locate()) != target {
                    self.update(.checking,"启动环境变化","正在重新检查。")
                    self.check(start:false,manual:true)
                    return
                }
                guard !app.isTerminated else {throw Issue("桌面版刚刚退出或重启，请核对当前进程。")}
                self.review(target,accepted,manual:false)
                if self.model.stage == .live && !self.model.codeStage.issue {
                    try await Task.sleep(nanoseconds:1_700_000_000)
                    if self.revision==rev && self.model.stage == .live && !self.model.codeStage.issue && self.windowState.activeTab == .overview {self.hideMainWindow()}
                }
            } catch {
                guard !Task.isCancelled, rev==self.revision else {return}
                let duringProbe=self.model.probing
                self.model.probing=false
                self.invalidate()
                self.model.networkError=duringProbe
                self.model.running = !self.liveApps.isEmpty
                if self.model.running, let app=self.liveApps.first, !self.isOurs(app) { self.model.canReopen=self.liveApps.count==1 }
                let reason=(error as? Issue)?.message ?? "未能完成检查，请核对应用和网络。"
                if duringProbe {self.cliFailure=reason}
                self.renderCLI()
                let delays=[2,5,10]
                let retryAllowed=duringProbe && attempt<delays.count
                let title=duringProbe ? "出口异常" : (self.model.running ? "请核对当前桌面版" : "启动已暂停")
                self.update(.warning,title,reason+(start ? " 未启动。" : "")+(retryAllowed ? " \(delays[attempt]) 秒后复查。" : ""),show:manual)
                if retryAllowed {
                    self.retry=Task { [weak self] in
                        do {try await Task.sleep(nanoseconds:UInt64(delays[attempt])*1_000_000_000)} catch {return}
                        guard let self, rev==self.revision else {return}
                        self.retry=nil
                        self.check(start:false,attempt:attempt+1)
                    }
                }
            }
        }
    }
    private func review(_ target:Target,_ policy:Policy,manual:Bool) {
        let apps=liveApps
        guard let app=apps.first else {standby();return}
        lastApps=identities(apps)
        model.running=true
        guard apps.count==1, isOurs(app), app.bundleURL?.standardizedFileURL.path==target.url.path else {
            external(apps); return
        }
        model.canReopen=true
        guard managedTarget==target, policy.approvedBuild==target.identity else {
            update(.unverified,"桌面版版本发生变化","请先保存工作，重开后重新确认版本。",show:manual)
            return
        }
        model.flags=Flags.inspect(app.processIdentifier)
        guard model.flags?.all==true else {
            update(.unverified,"启动参数未经核验","无法确认时区、语言或独立目录。请保存工作后重开。",show:manual)
            return
        }
        model.canReopen=false
        update(.live,"桌面版已核验","已核对当前进程的签名、启动参数和指定出口。",show:manual)
    }
}
@main struct Launcher {
    @MainActor static func main() async {
        if CommandLine.arguments.contains("--check-cli-entry") {
            let snapshot=CodeMonitor().read(force:true)
            guard let version=snapshot.selected, snapshot.warning==nil else {
                print(snapshot.warning ?? "未配置 CLI 入口。")
                exit(1)
            }
            do {
                try await validateNative(version)
                let access=try FilePolicy.load()
                let bin=versions.appendingPathComponent(version)
                try SandboxPlan(policy:access,bin:bin,eligible:false).preflight(bin)
                print("Claude Code \(version) · 入口文件一致 · \(snapshot.connection) · \(CodeProfile.name) · \(access.mode.title) · 官方签名通过 · \(snapshot.sessions.active) 个进程")
                exit(0)
            } catch {print((error as? Issue)?.message ?? "CLI 签名、版本或沙盒未通过。");exit(1)}
        }
        if CommandLine.arguments.contains("--check-app-update") {
            do {
                let result = try await AppUpdate.check()
                switch result {
                case .upToDate(let current, let latest):
                    let tag = latest?.tagName ?? current
                    print("已是最新 \(current)（GitHub 最新 \(tag)）")
                case .available(let release):
                    print("发现新版本 \(release.version)（\(release.tagName)）")
                }
                exit(0)
            } catch {
                print((error as? Issue)?.message ?? "检查应用更新失败。")
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--cli-update-check") {
            do {
                let outcome = try await CLIUpdate.check { _ in }
                switch outcome {
                case .upToDate(let v):
                    print("已是最新 \(v)")
                case .newer(let found):
                    CLIUpdate.discard(found)
                    print("发现 \(found.version)（未切换）")
                }
                exit(0)
            } catch {
                print((error as? Issue)?.message ?? "检查 CLI 更新失败。")
                exit(1)
            }
        }
        if CommandLine.arguments.contains("--check-only") {
            do {
                let (target, policy) = try await preflight()
                print("signature OK | two IP checks OK | Claude \(target.version) | reviewed version \(target.identity == policy.approvedBuild)")
                exit(target.identity == policy.approvedBuild ? 0 : 2)
            } catch {
                print((error as? Issue)?.message ?? "检查失败")
                exit(1)
            }
        }
        let app = NSApplication.shared
        if let old=NSWorkspace.shared.runningApplications.first(where:{
            $0.processIdentifier != getpid() && !$0.isTerminated && $0.bundleURL?.lastPathComponent == "Claude US.app" &&
                ($0.bundleIdentifier?.hasSuffix(".claudeus") == true || $0.bundleIdentifier == Bundle.main.bundleIdentifier)
        }) {
            let note=NSAlert()
            note.messageText="Claude US 已经在运行"
            note.informativeText="请先从菜单栏退出已打开的启动器，再打开这个版本。无需退出 Claude 桌面版。"
            note.addButton(withTitle:"知道了")
            NSApp.activate(ignoringOtherApps:true)
            note.runModal()
            _ = old
            return
        }
        let controller = Controller()
        app.setActivationPolicy(.accessory)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
