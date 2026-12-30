import Foundation
import Darwin
import os

private func runCmd(_ path: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do {
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    } catch {
        return -1
    }
}

private func fileInode(_ url: URL) throws -> UInt64 {
    var st = stat()
    guard lstat(url.path, &st) == 0 else { throw Issue("lstat failed") }
    return st.st_ino
}

private func listVersions() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: versions.path)) ?? []).sorted()
}

private func writeScript(_ url: URL, _ body: String) throws {
    try Data(body.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

@main struct CLIUpdateTests {
    static func main() async {
        do {
            let fm = FileManager.default
            let home = try canonical(fm.homeDirectoryForCurrentUser.path)
            guard home.hasPrefix("/private/tmp/claudeus-release."), home.hasSuffix("/cliupd-home"),
                  try canonical(Bundle.main.bundleURL.path).hasPrefix(home + "/") else {
                fputs("Refusing to run outside disposable cliupd-home\n", stderr)
                exit(70)
            }
            let curVer = CommandLine.arguments[1]
            let nextVer = CommandLine.arguments[2]
            let realIP = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard isIPv4(realIP) else { fputs("Invalid real IP on stdin\n", stderr); exit(71) }

            let homeURL = URL(fileURLWithPath: home, isDirectory: true)
            let curBin = versions.appendingPathComponent(curVer)
            let nextBin = versions.appendingPathComponent(nextVer)
            let scriptsDir = homeURL.appendingPathComponent("scripts", isDirectory: true)
            try fm.createDirectory(at: scriptsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

            // Initial setup: Policy, Code US Profile, original symlink -> curBin, then bind
            try CodeProfile.prepare()
            try Policy(expectedIPv4: realIP, approvedBuild: "test").save()
            try fm.createDirectory(at: commandFolder, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: cliEntry, withDestinationURL: curBin)
            try Install.bind(curVer)
            guard Install.currentGateInstalled(), try selectedVersion() == curVer else { exit(72) }

            let origMetaBefore = try Data(contentsOf: originalMetaFile)
            let entryInodeBefore = try fileInode(cliEntry)
            let entryBytesBefore = try Data(contentsOf: cliEntry)

            func resetOfflineMocks() {
                CLIUpdate.testHooks = CLIUpdate.TestHooks(
                    installerCommand: nil,
                    routeKey: { 1 },
                    checkPath: {},
                    checkIP: { _ in }
                )
            }

            // MARK: U1 - Fake installer produces newer signed version (copy of curBin as nextVer)
            do {
                let workspaceMarker = homeURL.appendingPathComponent("u1-ws")
                let script = scriptsDir.appendingPathComponent("u1.sh")
                try writeScript(script, """
                #!/bin/sh
                set -eu
                printf '%s' "$PWD" > "\(workspaceMarker.path)"
                mkdir -p "$HOME/.local/share/claude/versions"
                /bin/cp -c "\(curBin.path)" "$HOME/.local/share/claude/versions/\(nextVer)"
                chmod 700 "$HOME/.local/share/claude/versions/\(nextVer)"
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let steps = OSAllocatedUnfairLock(initialState: [String]())
                let outcome = try await CLIUpdate.check { s in
                    steps.withLock { $0.append(s) }
                }
                guard case .newer(let found) = outcome, found.version == nextVer else {
                    fputs("U1 FAIL: expected .newer(\(nextVer)), got \(outcome)\n", stderr); exit(81)
                }
                let recordedSteps = steps.withLock { $0 }
                guard recordedSteps.contains("正在核验出口…"),
                      recordedSteps.contains("正在下载官方 CLI…"),
                      recordedSteps.contains("正在复核出口与签名…") else {
                    fputs("U1 FAIL: missing progress steps \(recordedSteps)\n", stderr); exit(81)
                }
                guard !fm.fileExists(atPath: nextBin.path) else {
                    fputs("U1 FAIL: nextVer should not exist before apply\n", stderr); exit(81)
                }
                let wsPath = try String(contentsOf: workspaceMarker, encoding: .utf8)
                let applied = try await CLIUpdate.apply(found)
                guard applied == nextVer,
                      try selectedVersion() == nextVer,
                      Install.currentGateInstalled(),
                      fm.contentsEqual(atPath: cliEntry.path, andPath: Install.helper.path),
                      try Data(contentsOf: originalMetaFile) == origMetaBefore,
                      try fileInode(cliEntry) == entryInodeBefore,
                      try Data(contentsOf: cliEntry) == entryBytesBefore,
                      fm.fileExists(atPath: curBin.path),
                      fm.fileExists(atPath: nextBin.path),
                      !fm.fileExists(atPath: wsPath) else {
                    fputs("U1 FAIL: post-apply verification failed\n", stderr); exit(81)
                }
                // Reset back to curVer and remove nextBin
                try Install.bind(curVer)
                try fm.removeItem(at: nextBin)
                guard try fileInode(cliEntry) == entryInodeBefore else {
                    fputs("U1 FAIL: entry inode changed on rebind\n", stderr); exit(81)
                }
                print("PASS U1 newer version staged, verified, applied; CodeVersion updated, entry inode/hash & OriginalCLI unchanged")
            }

            // MARK: U2 - Fake installer installs only curVer -> .upToDate
            do {
                let workspaceMarker = homeURL.appendingPathComponent("u2-ws")
                let script = scriptsDir.appendingPathComponent("u2.sh")
                try writeScript(script, """
                #!/bin/sh
                set -eu
                printf '%s' "$PWD" > "\(workspaceMarker.path)"
                mkdir -p "$HOME/.local/share/claude/versions"
                /bin/cp -c "\(curBin.path)" "$HOME/.local/share/claude/versions/\(curVer)"
                chmod 700 "$HOME/.local/share/claude/versions/\(curVer)"
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let versionsBefore = listVersions()
                let outcome = try await CLIUpdate.check { _ in }
                let wsPath = try String(contentsOf: workspaceMarker, encoding: .utf8)
                guard outcome == .upToDate(curVer),
                      listVersions() == versionsBefore,
                      try selectedVersion() == curVer,
                      try fileInode(cliEntry) == entryInodeBefore,
                      !fm.fileExists(atPath: wsPath) else {
                    fputs("U2 FAIL: outcome=\(outcome)\n", stderr); exit(82)
                }
                print("PASS U2 up-to-date returns .upToDate, no file changes, temp dir deleted")
            }

            // MARK: U3 - Fake installer installs unsigned / tampered file -> error, versions untouched
            do {
                let workspaceMarker = homeURL.appendingPathComponent("u3-ws")
                let script = scriptsDir.appendingPathComponent("u3.sh")
                try writeScript(script, """
                #!/bin/sh
                set -eu
                printf '%s' "$PWD" > "\(workspaceMarker.path)"
                mkdir -p "$HOME/.local/share/claude/versions"
                /bin/cp /usr/bin/true "$HOME/.local/share/claude/versions/\(nextVer)"
                chmod 700 "$HOME/.local/share/claude/versions/\(nextVer)"
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let versionsBefore = listVersions()
                var threw = false
                do {
                    _ = try await CLIUpdate.check { _ in }
                } catch is Issue {
                    threw = true
                }
                let wsPath = try String(contentsOf: workspaceMarker, encoding: .utf8)
                guard threw, listVersions() == versionsBefore, !fm.fileExists(atPath: wsPath) else {
                    fputs("U3 FAIL: threw=\(threw)\n", stderr); exit(83)
                }
                print("PASS U3 unsigned/tampered download rejected, versions untouched, temp dir deleted")
            }

            // MARK: U4 - Route changes during download -> discard, no file changes
            do {
                let routeFlag = homeURL.appendingPathComponent("u4-route-changed")
                let workspaceMarker = homeURL.appendingPathComponent("u4-ws")
                let script = scriptsDir.appendingPathComponent("u4.sh")
                try writeScript(script, """
                #!/bin/sh
                set -eu
                printf '%s' "$PWD" > "\(workspaceMarker.path)"
                mkdir -p "$HOME/.local/share/claude/versions"
                /bin/cp -c "\(curBin.path)" "$HOME/.local/share/claude/versions/\(nextVer)"
                chmod 700 "$HOME/.local/share/claude/versions/\(nextVer)"
                /usr/bin/touch "\(routeFlag.path)"
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.routeKey = { fm.fileExists(atPath: routeFlag.path) ? 2 : 1 }
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let versionsBefore = listVersions()
                var errMsg = ""
                do {
                    _ = try await CLIUpdate.check { _ in }
                    fputs("U4 FAIL: expected route change error\n", stderr); exit(84)
                } catch let issue as Issue {
                    errMsg = issue.message
                }
                let wsPath = try String(contentsOf: workspaceMarker, encoding: .utf8)
                guard errMsg.contains("下载期间网络变化"),
                      listVersions() == versionsBefore,
                      !fm.fileExists(atPath: wsPath) else {
                    fputs("U4 FAIL: errMsg=\(errMsg)\n", stderr); exit(84)
                }
                try? fm.removeItem(at: routeFlag)
                print("PASS U4 route change during download discarded staged file, versions untouched")
            }

            // MARK: U5 - Active session -> rejected before any network check
            do {
                let dummySessionBin = versions.appendingPathComponent("0.0.7")
                try fm.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: dummySessionBin)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dummySessionBin.path)
                let proc = Process()
                proc.executableURL = dummySessionBin
                proc.arguments = ["30"]
                try proc.run()
                defer {
                    proc.terminate()
                    proc.waitUntilExit()
                    try? fm.removeItem(at: dummySessionBin)
                }
                // Brief pause so proc_listpids sees the running child
                try await Task.sleep(for: .milliseconds(100))
                let networkCalls = OSAllocatedUnfairLock(initialState: 0)
                CLIUpdate.testHooks = CLIUpdate.TestHooks(
                    installerCommand: { _, _ in ("/usr/bin/false", []) },
                    routeKey: { networkCalls.withLock { $0 += 1 }; return 1 },
                    checkPath: { networkCalls.withLock { $0 += 1 } },
                    checkIP: { _ in networkCalls.withLock { $0 += 1 } }
                )
                var errMsg = ""
                do {
                    _ = try await CLIUpdate.check { _ in }
                    fputs("U5 FAIL: expected active session refusal\n", stderr); exit(85)
                } catch let issue as Issue {
                    errMsg = issue.message
                }
                let calls = networkCalls.withLock { $0 }
                guard errMsg.contains("会话"), calls == 0 else {
                    fputs("U5 FAIL: errMsg=\(errMsg) networkCalls=\(calls)\n", stderr); exit(85)
                }
                print("PASS U5 active session rejected before any network request (networkCalls=0)")
            }

            // MARK: U6 - Fake installer sleeps 600s and spawns stubborn grandchild; cancel kills whole pgroup within 2.5s
            do {
                let infoFile = homeURL.appendingPathComponent("u6-info")
                let script = scriptsDir.appendingPathComponent("u6.sh")
                // Spawn a grandchild in the same process group that ignores SIGTERM to prove SIGKILL fallback works within 2.5s
                try writeScript(script, """
                #!/bin/sh
                /bin/sh -c 'trap "" TERM; exec /bin/sleep 600' &
                printf '%s\\n%s\\n' "$$" "$PWD" > "\(infoFile.path)"
                exec /bin/sleep 600
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let task = Task {
                    try await CLIUpdate.check { _ in }
                }
                var pgidStr = ""
                var wsPath = ""
                for _ in 0..<200 {
                    if let text = try? String(contentsOf: infoFile, encoding: .utf8) {
                        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
                        if lines.count >= 2 {
                            pgidStr = lines[0]
                            wsPath = lines[1]
                            break
                        }
                    }
                    try await Task.sleep(for: .milliseconds(25))
                }
                guard let pgid = Int32(pgidStr), pgid > 0, !wsPath.isEmpty else {
                    fputs("U6 FAIL: installer did not report pgid\n", stderr); exit(86)
                }
                // Wait briefly for grandchild to be spawned in the pgroup
                try await Task.sleep(for: .milliseconds(150))
                guard runCmd("/usr/bin/pgrep", ["-g", String(pgid)]) == 0 else {
                    fputs("U6 FAIL: process group \(pgid) not running before cancel\n", stderr); exit(86)
                }
                let cancelStart = ContinuousClock.now
                task.cancel()
                var cancelled = false
                do {
                    _ = try await task.value
                } catch is CancellationError {
                    cancelled = true
                }
                let elapsed = cancelStart.duration(to: .now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let stillRunning = runCmd("/usr/bin/pgrep", ["-g", String(pgid)]) == 0
                guard cancelled, !stillRunning, seconds < 2.5, !fm.fileExists(atPath: wsPath) else {
                    fputs("U6 FAIL: cancelled=\(cancelled) stillRunning=\(stillRunning) elapsed=\(seconds)s wsExists=\(fm.fileExists(atPath: wsPath))\n", stderr)
                    exit(86)
                }
                print(String(format: "PASS U6 cancel killed process group %d (with SIGTERM-ignoring grandchild) in %.3fs and removed temp dir", pgid, seconds))
            }

            // MARK: U7 - versions/<nextVer> already exists with different content -> refuse without overwrite
            do {
                let sentinel = Data("existing-different-content".utf8)
                try sentinel.write(to: nextBin)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nextBin.path)
                defer { try? fm.removeItem(at: nextBin) }

                let script = scriptsDir.appendingPathComponent("u7.sh")
                try writeScript(script, """
                #!/bin/sh
                set -eu
                mkdir -p "$HOME/.local/share/claude/versions"
                /bin/cp -c "\(curBin.path)" "$HOME/.local/share/claude/versions/\(nextVer)"
                chmod 700 "$HOME/.local/share/claude/versions/\(nextVer)"
                """)
                resetOfflineMocks()
                CLIUpdate.testHooks.installerCommand = { _, _ in (script.path, []) }
                let outcome = try await CLIUpdate.check { _ in }
                guard case .newer(let found) = outcome, found.version == nextVer else {
                    fputs("U7 FAIL: expected .newer(\(nextVer))\n", stderr); exit(87)
                }
                defer { CLIUpdate.discard(found) }
                var threw = false
                do {
                    _ = try await CLIUpdate.apply(found)
                } catch is Issue {
                    threw = true
                }
                guard threw,
                      try Data(contentsOf: nextBin) == sentinel,
                      try selectedVersion() == curVer else {
                    fputs("U7 FAIL: existing file overwritten or apply succeeded\n", stderr); exit(87)
                }
                print("PASS U7 existing version with different content refused without overwrite")
            }

            // MARK: U8 - Real networked installer in isolated temp HOME (check only, NEVER apply)
            do {
                CLIUpdate.testHooks = CLIUpdate.TestHooks()
                let versionsBefore = listVersions()
                let outcome = try await CLIUpdate.check { _ in }
                let desc: String
                switch outcome {
                case .upToDate(let v):
                    desc = "upToDate(\(v))"
                case .newer(let found):
                    desc = "newer(\(found.version)) discarded"
                    CLIUpdate.discard(found)
                }
                guard listVersions() == versionsBefore,
                      try selectedVersion() == curVer,
                      try fileInode(cliEntry) == entryInodeBefore,
                      try Data(contentsOf: cliEntry) == entryBytesBefore else {
                    fputs("U8 FAIL: test home mutated during check\n", stderr); exit(88)
                }
                print("PASS U8 real networked check in temp HOME completed (\(desc)) without applying")
            }

            exit(0)
        } catch {
            fputs("UNEXPECTED ERROR: \(error)\n", stderr)
            exit(99)
        }
    }
}
