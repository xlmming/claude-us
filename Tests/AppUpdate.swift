import AppKit
import Darwin
import Foundation
import SwiftUI

@main struct AppUpdateTests {
    @MainActor static func main() async {
        do {
            let fm = FileManager.default
            let home = try canonical(fm.homeDirectoryForCurrentUser.path)
            guard home.hasPrefix("/private/tmp/claudeus-release."), home.hasSuffix("/appupd-home") else {
                print("FAIL unsafe test home", home)
                exit(50)
            }
            let dmgPath = URL(fileURLWithPath: CommandLine.arguments[1])
            let oldGatePath = URL(fileURLWithPath: CommandLine.arguments[2])
            let cliVersion = CommandLine.arguments[3]
            let dmgData = try Data(contentsOf: dmgPath)
            let dmgSHA = try AppUpdate.sha256File(dmgPath)
            let dmgName = dmgPath.lastPathComponent
            let builtVersion = appVersion

            // A1: Version parsing & component-padded comparison
            guard AppUpdate.normalizeVersion("v1.0") == "1.0",
                  AppUpdate.normalizeVersion("V1.2.3") == "1.2.3",
                  AppUpdate.normalizeVersion("1.0.0.1") == "1.0.0.1",
                  AppUpdate.normalizeVersion("v1") == nil,
                  AppUpdate.normalizeVersion("v1.0-beta") == nil,
                  AppUpdate.normalizeVersion("../1.0") == nil else {
                print("FAIL A1 normalizeVersion")
                exit(51)
            }
            guard AppUpdate.compareVersions("1.0", "1.0.0") == .orderedSame,
                  AppUpdate.compareVersions("1.0.1", "1.0") == .orderedDescending,
                  AppUpdate.compareVersions("1.1", "1.0.9") == .orderedDescending,
                  AppUpdate.compareVersions("1.10", "1.2") == .orderedDescending,
                  AppUpdate.compareVersions("0.9.9", "1.0") == .orderedAscending else {
                print("FAIL A1 compareVersions")
                exit(52)
            }
            print("PASS A1 version normalization and padded numeric comparison")

            // A2: Allowed GitHub HTTPS URL guard
            guard AppUpdate.isAllowedGitHubURL(URL(string: "https://api.github.com/repos/\(githubRepo)/releases/latest")!, apiOnly: true),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "https://github.com/\(githubRepo)")!, apiOnly: true),
                  AppUpdate.isAllowedGitHubURL(URL(string: "https://github.com/\(githubRepo)/releases/download/v1.0/a.dmg")!),
                  AppUpdate.isAllowedGitHubURL(URL(string: "https://objects.githubusercontent.com/some/path")!),
                  AppUpdate.isAllowedGitHubURL(URL(string: "https://release-assets.githubusercontent.com/some/path")!),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "http://github.com/a/b")!),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "https://github.com.evil.example/a")!),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "https://evil.example/a")!),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "https://user@github.com/a")!),
                  !AppUpdate.isAllowedGitHubURL(URL(string: "https://github.com:8443/a")!) else {
                print("FAIL A2 URL guard")
                exit(53)
            }
            print("PASS A2 GitHub HTTPS URL allowlist and redirect host guard")

            // Helper to build GitHub release JSON
            func makeReleaseJSON(tag: String, draft: Bool = false, prerelease: Bool = false,
                                 dmgAssetName: String = dmgName,
                                 dmgURL: String = "https://github.com/\(githubRepo)/releases/download/v\(builtVersion)/\(dmgName)",
                                 includeSums: Bool = true,
                                 htmlURL: String = "https://github.com/\(githubRepo)/releases/tag/v\(builtVersion)") throws -> Data {
                var assets: [[String: Any]] = [[
                    "name": dmgAssetName,
                    "browser_download_url": dmgURL,
                    "size": dmgData.count,
                ]]
                if includeSums {
                    assets.append([
                        "name": "SHA256SUMS",
                        "browser_download_url": "https://github.com/\(githubRepo)/releases/download/v\(builtVersion)/SHA256SUMS",
                        "size": 128,
                    ])
                }
                let obj: [String: Any] = [
                    "tag_name": tag,
                    "body": "## Changes\n- Release \(tag)",
                    "html_url": htmlURL,
                    "published_at": "2026-12-30T15:00:00Z",
                    "draft": draft,
                    "prerelease": prerelease,
                    "assets": assets,
                ]
                return try JSONSerialization.data(withJSONObject: obj)
            }

            // A3: Release JSON parsing & check()
            let validJSON = try makeReleaseJSON(tag: "v\(builtVersion)")
            let parsed = try AppUpdate.parseRelease(validJSON)
            guard parsed.version == builtVersion, parsed.dmgName == dmgName, parsed.notes.contains("Release") else {
                print("FAIL A3 parse valid")
                exit(54)
            }
            for badJSON in [
                try makeReleaseJSON(tag: "v\(builtVersion)", draft: true),
                try makeReleaseJSON(tag: "v\(builtVersion)", prerelease: true),
                try makeReleaseJSON(tag: "v\(builtVersion)", includeSums: false),
                try makeReleaseJSON(tag: "v\(builtVersion)", dmgAssetName: "wrong.dmg"),
                try makeReleaseJSON(tag: "v\(builtVersion)", dmgURL: "https://evil.example/a.dmg"),
                try makeReleaseJSON(tag: "v\(builtVersion)", htmlURL: "https://github.com/other/repo/releases/tag/v1.0"),
            ] {
                do {
                    _ = try AppUpdate.parseRelease(badJSON)
                    print("FAIL A3 expected parse rejection")
                    exit(55)
                } catch is Issue {}
            }
            AppUpdate.testHooks.currentVersion = { builtVersion }
            AppUpdate.testHooks.fetchRelease = { (200, validJSON) }
            if case .upToDate(let c, let latest) = try await AppUpdate.check(), c == builtVersion, latest?.version == builtVersion {
                // ok
            } else {
                print("FAIL A3 expected upToDate")
                exit(56)
            }
            AppUpdate.testHooks.currentVersion = { "0.9" }
            guard case .available(let rel) = try await AppUpdate.check(), rel.version == builtVersion else {
                print("FAIL A3 expected available")
                exit(57)
            }
            AppUpdate.testHooks.fetchRelease = { (404, Data()) }
            do { _ = try await AppUpdate.check(); exit(58) } catch is Issue {}
            AppUpdate.testHooks.fetchRelease = { (429, Data()) }
            do { _ = try await AppUpdate.check(); exit(59) } catch is Issue {}
            print("PASS A3 release JSON parsing, status handling, draft/prerelease/missing-checksum/evil-URL rejection")

            // A4: SHA256SUMS parsing
            let goodSums = Data("\(dmgSHA)  \(dmgName)\n".utf8)
            let starSums = Data("\(dmgSHA.uppercased()) *\(dmgName)\n".utf8)
            guard try AppUpdate.parseSHA256(goodSums, filename: dmgName) == dmgSHA,
                  try AppUpdate.parseSHA256(starSums, filename: dmgName) == dmgSHA else {
                print("FAIL A4 good SHA256SUMS")
                exit(60)
            }
            for badSums in [
                Data("deadbeef  \(dmgName)\n".utf8),
                Data("\(dmgSHA)  other.dmg\n".utf8),
                Data("\(dmgSHA)  \(dmgName)\n\(dmgSHA)  \(dmgName)\n".utf8),
            ] {
                do {
                    _ = try AppUpdate.parseSHA256(badSums, filename: dmgName)
                    print("FAIL A4 expected SHA256SUMS rejection")
                    exit(61)
                } catch is Issue {}
            }
            print("PASS A4 SHA256SUMS exact/star/missing/duplicate/invalid-hex checks")

            // A5: Real DMG download, SHA256 mismatch rejection, full verification, and atomic RENAME_SWAP install
            let badSumsData = Data((String(repeating: "0", count: 64) + "  \(dmgName)\n").utf8)
            AppUpdate.testHooks.downloadFile = { url, dest, onProg in
                if url == rel.checksumsURL {
                    try badSumsData.write(to: dest)
                } else {
                    try dmgData.write(to: dest)
                    onProg(Int64(dmgData.count), Int64(dmgData.count))
                }
            }
            let appsDir = URL(fileURLWithPath: home + "/Apps", isDirectory: true)
            try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
            let fixtureApp = appsDir.appendingPathComponent("Claude US.app", isDirectory: true)
            func createOldApp(at url: URL) throws {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try Data("old-marker".utf8).write(to: url.appendingPathComponent("Contents/old.txt"))
            }
            try createOldApp(at: fixtureApp)
            do {
                _ = try await AppUpdate.downloadAndVerify(rel, targetApp: fixtureApp) { _ in }
                print("FAIL A5 expected SHA256 mismatch failure")
                exit(62)
            } catch is Issue {}
            print("PASS A5a mismatched SHA256SUMS rejected before mounting DMG")

            AppUpdate.testHooks.downloadFile = { url, dest, onProg in
                if url == rel.checksumsURL {
                    try goodSums.write(to: dest)
                } else {
                    try dmgData.write(to: dest)
                    onProg(Int64(dmgData.count), Int64(dmgData.count))
                }
            }
            let staged = try await AppUpdate.downloadAndVerify(rel, targetApp: fixtureApp) { _ in }
            guard staged.release.version == builtVersion, staged.expectedSHA256 == dmgSHA,
                  fm.fileExists(atPath: staged.verifiedAppPath.path),
                  AppUpdate.canInstallInPlace(fixtureApp) else {
                print("FAIL A5b staged verification")
                exit(63)
            }

            // Prepare CLI takeover state in test HOME using old helper so we verify gate sync + OriginalCLI preservation
            try CodeProfile.prepare()
            try Policy(expectedIPv4: "192.0.2.10", approvedBuild: "test").save()
            try fm.createDirectory(at: commandFolder, withIntermediateDirectories: true)
            try fm.createDirectory(at: originalBackupDir, withIntermediateDirectories: true)
            let meta = OriginalCLIBackup(kind: .symlink, linkTarget: versions.appendingPathComponent(cliVersion).path)
            let metaBytes = try JSONEncoder().encode(meta)
            try storePrivate(metaBytes, to: originalMetaFile)
            try fm.copyItem(at: oldGatePath, to: cliEntry)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cliEntry.path)
            try storePrivate(Data((cliVersion + "\n").utf8), to: codeVersionFile)

            let outcome1 = try await AppUpdate.installStaged(staged, targetApp: fixtureApp)
            let installedInfoData = try Data(contentsOf: fixtureApp.appendingPathComponent("Contents/Info.plist"))
            let installedPlist = try PropertyListSerialization.propertyList(from: installedInfoData, format: nil) as! [String: Any]
            let newHelperURL = fixtureApp.appendingPathComponent("Contents/Helpers/claude-us")
            guard outcome1.version == builtVersion, outcome1.gateSynced, outcome1.gatePendingReason == nil,
                  installedPlist["CFBundleShortVersionString"] as? String == builtVersion,
                  !fm.fileExists(atPath: fixtureApp.appendingPathComponent("Contents/old.txt").path),
                  !fm.fileExists(atPath: staged.root.path),
                  fm.contentsEqual(atPath: cliEntry.path, andPath: newHelperURL.path),
                  try Data(contentsOf: originalMetaFile) == metaBytes else {
                print("FAIL A5c installStaged idle", outcome1)
                exit(64)
            }
            print("PASS A5b/c real DMG verified, atomically swapped via RENAME_SWAP, and CLI gate synced cleanly while preserving OriginalCLI")

            // A5d: Active CLI session prevents overwriting ~/.local/bin/claude while app swap still succeeds
            let fixtureApp2 = appsDir.appendingPathComponent("Claude US Active.app", isDirectory: true)
            try createOldApp(at: fixtureApp2)
            try fm.removeItem(at: cliEntry)
            try fm.copyItem(at: oldGatePath, to: cliEntry)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cliEntry.path)
            let fakeVer = versions.appendingPathComponent("0.0.7")
            let sleeper = Process()
            sleeper.executableURL = fakeVer
            try sleeper.run()
            defer {
                sleeper.terminate()
                sleeper.waitUntilExit()
            }
            try await Task.sleep(nanoseconds: 250_000_000)
            guard sleeper.isRunning else {
                print("FAIL A5d sleeper fixture did not stay running")
                exit(65)
            }

            let staged2 = try await AppUpdate.downloadAndVerify(rel, targetApp: fixtureApp2) { _ in }
            let outcome2 = try await AppUpdate.installStaged(staged2, targetApp: fixtureApp2)
            guard outcome2.version == builtVersion, !outcome2.gateSynced, outcome2.gatePendingReason != nil,
                  fm.contentsEqual(atPath: cliEntry.path, andPath: oldGatePath.path),
                  !fm.fileExists(atPath: fixtureApp2.appendingPathComponent("Contents/old.txt").path) else {
                print("FAIL A5d active session gate preservation", outcome2)
                exit(65)
            }
            print("PASS A5d active CLI session prevented gate overwrite while atomic app swap succeeded")

            // A6: UpdateView + Unified MainWindowView render check (all 4 tabs)
            AppUpdate.testHooks.currentVersion = nil
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            let updateHost = NSHostingView(rootView: UpdateView(autoCheck: false) {})
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 512, height: 520),
                               styleMask: [.titled], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: .darkAqua)
            win.contentView = updateHost
            updateHost.layoutSubtreeIfNeeded()
            win.setContentSize(updateHost.fittingSize)
            updateHost.layoutSubtreeIfNeeded()
            guard updateHost.fittingSize.width >= 480, updateHost.fittingSize.height >= 300,
                  let rep = updateHost.bitmapImageRepForCachingDisplay(in: updateHost.bounds) else {
                print("FAIL A6 UpdateView render", updateHost.fittingSize)
                exit(66)
            }
            updateHost.cacheDisplay(in: updateHost.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                print("FAIL A6 UpdateView PNG encode")
                exit(66)
            }
            try png.write(to: URL(fileURLWithPath: home + "/../update-view-dark.png"))
            let m = Model()
            m.ip = "192.0.2.10"
            m.checked = Date()
            m.codeProfile = CodeProfile.name
            m.fileStatus = "文件保护 · 0 个目录"
            m.codeDetail = "Liming Code 自动接入 · 每次启动前单独核验"
            let ws = WindowState()
            ws.settingsPolicy = Policy(expectedIPv4: "192.0.2.10", approvedBuild: "test")
            for tab in AppTab.allCases {
                ws.activeTab = tab
                let mainHost = NSHostingView(rootView: MainWindowView(model: m, state: ws, autoCheckUpdates: false))
                let mw = MainWindow(contentRect: NSRect(x: 0, y: 0, width: MainWindowLayout.width, height: MainWindowLayout.height),
                                    styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
                mw.appearance = NSAppearance(named: .darkAqua)
                mw.titleVisibility = .hidden
                mw.titlebarAppearsTransparent = true
                mw.level = .normal
                mw.contentView = mainHost
                mw.setContentSize(NSSize(width: MainWindowLayout.width, height: MainWindowLayout.height))
                mainHost.layoutSubtreeIfNeeded()
                guard mw.level == .normal,
                      abs(mainHost.frame.width - MainWindowLayout.width) < 2,
                      abs(mainHost.frame.height - MainWindowLayout.height) < 2,
                      let mrep = mainHost.bitmapImageRepForCachingDisplay(in: mainHost.bounds) else {
                    print("FAIL A6 MainWindowView render", tab, mainHost.frame.size)
                    exit(67)
                }
                mainHost.cacheDisplay(in: mainHost.bounds, to: mrep)
                if let mpng = mrep.representation(using: .png, properties: [:]) {
                    try mpng.write(to: URL(fileURLWithPath: home + "/../main-\(tab.rawValue)-dark.png"))
                }
            }
            print("PASS A6 UpdateView and unified MainWindowView (all 4 tabs exact 480x600, normal window level) rendered cleanly", updateHost.fittingSize)
            exit(0)
        } catch {
            print("FAIL AppUpdateTests error:", error)
            exit(99)
        }
    }
}
