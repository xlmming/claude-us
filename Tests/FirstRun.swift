import Foundation
import AppKit
import SwiftUI
import Darwin

@main struct FirstRunCheck {
    @MainActor static func main() async {
        do {
            let temp=URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
            let real=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
            guard temp.path.hasPrefix("/tmp/claudeus-release.") || temp.path.hasPrefix("/private/tmp/claudeus-release.") else {exit(80)}
            guard real.path==temp.appendingPathComponent("clean").path,storage.resolvingSymlinksInPath().path.hasPrefix(real.path+"/") else {exit(81)}
            let fm=FileManager.default
            guard !fm.fileExists(atPath:Policy.file.path),!fm.fileExists(atPath:codeVersionFile.path) else {exit(82)}
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            print("Clean home: no bundled policy, no stored version.")
            let view=SettingsView(previous:nil) {_ in}
            let v=NSHostingView(rootView:view)
            let win=NSWindow(contentRect:NSRect(x:0,y:0,width:452,height:440),styleMask:[.titled],backing:.buffered,defer:false)
            win.contentView=v
            v.layoutSubtreeIfNeeded()
            win.setContentSize(v.fittingSize)
            v.layoutSubtreeIfNeeded()
            guard let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds) else {exit(89)}
            v.cacheDisplay(in:v.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:temp.appendingPathComponent("first.png"))
            print("Rendered first use.",v.fittingSize)
            guard isIPv4("192.0.2.44"), !isIPv4("0.0.0.444"), !isIPv4("1.2.3.4\n") else {exit(83)}
            let ip=String(decoding:FileHandle.standardInput.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            try await Install.commit(ip:ip,previous:nil)
            let p=try Policy.read()
            guard p.expectedIPv4==ip, p.approvedBuild=="unreviewed" else {exit(84)}
            let approved:String
            if fm.fileExists(atPath:"/Applications/Claude.app") || fm.fileExists(atPath:real.appendingPathComponent("Applications/Claude.app").path) {
                let (a,s) = try await preflight()
                guard s==p else {exit(85)}
                approved=a.identity
                print("PASS first-run IP check, storage and signed desktop preflight")
            } else {
                do { _ = try Target.locate(); exit(109) } catch is Issue {}
                approved=p.approvedBuild
                print("PASS CLI-only setup, no installed desktop. Desktop launch tested separately with a fixture.")
            }
            try Policy(expectedIPv4:p.expectedIPv4,approvedBuild:approved).save()
            if let version=Install.candidates.first {
                let official=versions.appendingPathComponent(version)
                try fm.createDirectory(at:commandFolder,withIntermediateDirectories:true)
                try Data("original-file".utf8).write(to:cliEntry,options:.withoutOverwriting)
                try fm.setAttributes([.posixPermissions:0o640], ofItemAtPath:cliEntry.path)
                try Install.bind(version)
                guard try selectedVersion()==version, cliEntry.lastPathComponent=="claude",
                      !fm.fileExists(atPath:legacyIndependentEntry.path), Install.configured(), Install.currentGateInstalled() else {exit(86)}
                try Install.verifyHelper(cliEntry)
                let entryBytes=try Data(contentsOf:cliEntry)
                let metadata=try Data(contentsOf:originalMetaFile)
                let backupBytes=try Data(contentsOf:originalBinaryFile)
                func checkRefusal() throws {
                    do { _ = try Install.restore(); exit(101) } catch is Issue {}
                    guard try Data(contentsOf:cliEntry)==entryBytes,
                          try Data(contentsOf:originalBinaryFile)==backupBytes,
                          try selectedVersion()==version else { exit(102) }
                }
                try fm.removeItem(at:originalMetaFile)
                try checkRefusal()
                for bad in ["{broken", "{\"kind\":\"absent\"}", "{\"kind\":\"file\",\"permissions\":-1}"] {
                    try storePrivate(Data(bad.utf8),to:originalMetaFile)
                    try checkRefusal()
                    do { try Install.bind(version); exit(103) } catch is Issue {}
                    guard try Data(contentsOf:originalBinaryFile)==backupBytes else { exit(104) }
                }
                try storePrivate(metadata,to:originalMetaFile)
                print("PASS missing, corrupt, inconsistent backup records preserved on restore and rebind")
                _ = try Install.restore()
                let restoredMode=(try fm.attributesOfItem(atPath:cliEntry.path)[.posixPermissions] as? NSNumber)?.intValue
                guard restoredMode==0o640 else { exit(105) }
                print("PASS restored file content and mode")
                guard !Install.configured(), (try? selectedVersion()) == nil,
                      try String(contentsOf:cliEntry,encoding:.utf8)=="original-file" else {exit(90)}
                try fm.removeItem(at:cliEntry)

                try fm.createSymbolicLink(at:cliEntry,withDestinationURL:official)
                try Install.bind(version)
                guard Install.configured(), (try cliEntry.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false else {exit(91)}
                let linkMeta=try Data(contentsOf:originalMetaFile)
                try storePrivate(try JSONEncoder().encode(OriginalCLIBackup(kind:.symlink,linkTarget:"unavailable-fixture-target")),to:originalMetaFile)
                do { _ = try Install.restore(); exit(106) } catch is Issue {}
                guard fm.fileExists(atPath:originalMetaFile.path), try Data(contentsOf:cliEntry)==entryBytes else { exit(107) }
                try storePrivate(linkMeta,to:originalMetaFile)
                _ = try Install.restore()
                print("PASS broken symlink target preserves original metadata")
                var lstatInfo = stat()
                guard !Install.configured(), lstat(cliEntry.path,&lstatInfo)==0, (lstatInfo.st_mode & S_IFMT)==S_IFLNK,
                      try fm.destinationOfSymbolicLink(atPath:cliEntry.path)==official.path else {exit(92)}

                try Install.bind(version)
                try? fm.removeItem(at:originalBackupDir)
                _ = try Install.restore()
                guard !Install.configured(), lstat(cliEntry.path,&lstatInfo)==0, (lstatInfo.st_mode & S_IFMT)==S_IFLNK,
                      try fm.destinationOfSymbolicLink(atPath:cliEntry.path)==official.path else {exit(93)}
                let savedPolicy = Policy(expectedIPv4:p.expectedIPv4,approvedBuild:approved)
                let previewPolicy = Policy(expectedIPv4:"192.0.2.88",approvedBuild:approved)
                func snap(_ root:SettingsView, _ name:String) throws {
                    let host = NSHostingView(rootView:root)
                    let w = NSWindow(contentRect:NSRect(x:0,y:0,width:452,height:500),styleMask:[.titled],backing:.buffered,defer:false)
                    w.appearance = NSAppearance(named:.darkAqua)
                    w.contentView = host
                    host.layoutSubtreeIfNeeded()
                    w.setContentSize(host.fittingSize)
                    host.layoutSubtreeIfNeeded()
                    if let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                        host.cacheDisplay(in:host.bounds,to:rep)
                        try rep.representation(using:.png,properties:[:])?.write(to:temp.appendingPathComponent(name))
                    }
                }
                try snap(SettingsView(previous:nil) {_ in}, "preview-first-dark.png")
                try snap(SettingsView(previous:previewPolicy) {_ in}, "preview-restored-dark.png")
                try Install.bind(version)
                try snap(SettingsView(previous:previewPolicy) {_ in}, "preview-active-dark.png")
                let activeSettings = NSHostingView(rootView:SettingsView(previous:savedPolicy) {_ in})
                activeSettings.layoutSubtreeIfNeeded()
                guard Install.configured(), Install.currentGateInstalled() else {exit(94)}
                print("One-click claude takeover and restore (file, symlink, fallback) OK.")
            } else {exit(87)}
            exit(0)
        } catch {print("ERROR",error);exit(88)}
    }
}
