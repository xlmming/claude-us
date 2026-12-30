import Foundation
import Darwin
import os

func sendError(_ message:String) {
    FileHandle.standardError.write(Data(("Claude US · " + message + "\n").utf8))
}
func rejectProxyOverrides() throws {
    for key in ["HTTPS_PROXY","HTTP_PROXY","ALL_PROXY","GRPC_PROXY","https_proxy","http_proxy","all_proxy","grpc_proxy"] {
        if let value = getenv(key), value.pointee != 0 {
            throw Issue("调用环境设置了独立代理，无法确认与出口检查使用同一路径，未启动。")
        }
    }
    for key in ["ANTHROPIC_BASE_URL","ANTHROPIC_BEDROCK_BASE_URL","ANTHROPIC_VERTEX_BASE_URL","CLAUDE_CODE_USE_BEDROCK","CLAUDE_CODE_USE_VERTEX"] {
        if let value = getenv(key), value.pointee != 0 {
            throw Issue("调用环境指定了其他 API 地址或云平台，无法确认与出口检查使用同一路径，未启动。")
        }
    }
}

private struct LaunchSnapshot: Sendable {
    let version: String
    let policy: Policy
    let route: Int
    let profileID: String
    let files: FilePolicy
    let initialStamp: String
    let deadline: ContinuousClock.Instant
    var bin: URL { versions.appendingPathComponent(version) }

    func validate(committed: FilePolicy? = nil) throws {
        try CheckProcess.check(deadline)
        guard try CodeProfile.identity() == profileID else { throw CodeProfile.invalid }
        guard try FilePolicy.load() == (committed ?? files) else { throw FilePolicy.changed }
        guard route != 0, routeKey() == route, try Policy.read() == policy, try selectedVersion() == version else {
            throw Issue("检查期间网络或配置变化，请重新运行。")
        }
        guard try cliFileStamp(bin) == initialStamp else {
            throw Issue("检查期间 Claude Code 文件变化，请重试。")
        }
        try CheckProcess.check(deadline)
    }

    // On failure the group cancels AND joins both tasks before returning.
    // No verification process can survive a failed check or the exec boundary.
    func verify(_ plan: SandboxPlan, attempts: OSAllocatedUnfairLock<Int>) async throws {
        let policy = self.policy
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try plan.preflight(bin, until:deadline)
                guard try verifyCLI(bin, until:deadline) == initialStamp else {
                    throw Issue("检查期间 Claude Code 文件发生变化，请重试。")
                }
            }
            group.addTask {
                try await CLIRetry.run(until:deadline, validate:{ try validate() }) { number,limit in
                    attempts.withLock { $0 = number }
                    try await checkRound(policy,limit:limit)
                }
            }
            group.addTask {
                try await Task.sleep(until:deadline, clock:.continuous)
                throw CLIRetry.expired
            }
            defer { group.cancelAll() }
            // The deadline task can only throw. The other two must both succeed.
            _ = try await group.next()
            _ = try await group.next()
        }
        try validate()
    }
}

@main struct CodeGate {
    static func main() async {
        let deadline = ContinuousClock.now.advanced(by:CLIRetry.budget)
        var ver = ""
        let attempts = OSAllocatedUnfairLock(initialState:0)
        var checkedDirectory: String?
        let diagnostic = CommandLine.argc == 2 && CommandLine.arguments[1] == "--claude-us-check"
        do {
            ver = try selectedVersion()
            let policy = try Policy.read()
            let bin = versions.appendingPathComponent(ver)
            let route = routeKey()
            try rejectProxyOverrides()
            let callerSelected = try CodeProfile.validateCaller()
            let profileID = try CodeProfile.identity()
            checkedDirectory = profileID
            let files = try FilePolicy.load()
            let first = CommandLine.argc > 1 ? String(cString:CommandLine.unsafeArgv[1]!) : ""
            if first == "update" || first == "install" {
                sendError("Claude US 保护入口不在会话内更新官方 CLI。请打开 Claude US 设置，点击「检查 CLI 更新…」。")
                exit(78)
            }
            let eligible = !["--version","-v","-V","--help","-h","auth","doctor","--claude-us-check"].contains(first)
            let login = first == "auth" && CommandLine.argc > 2 && String(cString:CommandLine.unsafeArgv[2]!) == "login"
            let plan = try SandboxPlan(policy:files,bin:bin,eligible:eligible,allowOpen:login)
            let snapshot = try LaunchSnapshot(version:ver, policy:policy, route:route, profileID:profileID,
                                              files:files, initialStamp:cliFileStamp(bin), deadline:deadline)
            try await snapshot.verify(plan,attempts:attempts)
            let rounds = attempts.withLock { $0 }
            var local = environment
            local["DISABLE_AUTOUPDATER"] = "1"
            local["CLAUDE_CONFIG_DIR"] = CodeProfile.url.path
            let childEnvironment = try plan.childEnvironment(base:local)
            if diagnostic {
                try checkPath()
                try snapshot.validate()
                print("Claude Code \(ver) · 官方签名和两站出口核验通过 · \(policy.expectedIPv4) · \(zone) · en_US.UTF-8 · \(CodeProfile.name) · \(files.mode.title) · 第 \(rounds) 轮通过")
                return
            }
            let pid = getpid()
            guard let mark = processStamp(pid) else { throw Issue("无法核对 Claude Code 进程。") }
            purgeOldSessions()
            try checkPath()
            try snapshot.validate()
            let committed = try files.commit(plan, until:deadline)
            do {
                try (profileID + ":" + mark + ":" + files.mode.rawValue).write(to:ticket(pid),atomically:true,encoding:.utf8)
                try CodeResult(at:Date(),version:ver,error:nil,attempts:rounds,directoryID:profileID,callerSelectedProfile:callerSelected,fileMode:files.mode.rawValue,usedOnce:plan.grants.contains(where:{$0.temporary})).save()
                // A one-shot grant can change the file policy at commit.
                try checkPath()
                try snapshot.validate(committed:committed)
                try plan.replace(with:bin,environment:childEnvironment,until:deadline)
            } catch {
                try? FileManager.default.removeItem(at:ticket(pid))
                throw error
            }
        } catch {
            let message = (error as? Issue)?.message ?? "检查未完成，请核对已安装的 Claude Code 和设置。"
            if !diagnostic { try? CodeResult(at:Date(),version:ver,error:message,attempts:attempts.withLock { $0 },directoryID:checkedDirectory).save() }
            sendError(message)
            exit(78)
        }
    }
}
