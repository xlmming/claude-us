import Foundation
import Darwin

// All verification commands are leaf processes. Do not put a shell between the
// owner and the child. Only this scope can reap the child or signal its PID.
enum CheckProcess {
    static let timeout = Issue("启动检查超过时间限制，未启动。请稍后重试。")
    static let failed = Issue("本地校验程序未能正常完成。")
    static func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw timeout }
    }

    /// Run on a worker, never on the menu's main actor. stdin/out/err are private.
    static func run(_ path: String, _ arguments: [String],
                    until deadline: ContinuousClock.Instant) throws -> Int32 {
        try check(deadline)
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw failed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attr) == 0 else { throw failed }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { throw failed }
        if #available(macOS 26.0, *) {
            guard posix_spawn_file_actions_addchdir(&actions, "/") == 0 else { throw failed }
        } else {
            guard posix_spawn_file_actions_addchdir_np(&actions, "/") == 0 else { throw failed }
        }
        for fd: Int32 in [0, 1, 2] {
            guard posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", O_RDWR, 0) == 0 else { throw failed }
        }
        let strings = ([path] + arguments + ["PATH=/usr/bin:/bin"]).map { strdup($0) }
        defer { for item in strings { free(item) } }
        guard !strings.contains(where: { $0 == nil }) else { throw failed }
        var argv = Array(strings.dropLast()) + [nil]
        var envp = [strings[strings.count - 1], nil]
        var pid: pid_t = 0
        try check(deadline)
        guard posix_spawn(&pid, path, &actions, &attr, &argv, &envp) == 0, pid > 0 else { throw failed }
        var status: Int32 = 0
        while true {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                try check(deadline)
                guard (status & 0x7f) == 0 else { throw failed }
                return (status >> 8) & 0xff
            }
            if result < 0 {
                if errno == EINTR { continue }
                throw failed
            }
            do {
                try check(deadline)
            } catch {
                // This is a disposable verifier, never Claude or any user session.
                // It cannot be reused as another PID until reaped by this parent.
                _ = kill(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                throw error
            }
            usleep(10_000)
        }
    }

    // A structured worker inherits cancellation and must finish before the
    // caller leaves. Used for blocking file/signature work in GUI actions.
    static func worker<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try Task.checkCancellation()
                return try work()
            }
            guard let value = try await group.next() else { throw CancellationError() }
            return value
        }
    }

    static let installerTimeout = Issue("官方 CLI 下载超过时间限制，已取消。请稍后重试。")

    /// Run an official CLI installer in its own process group with an explicit environment.
    /// stdin/stdout go to /dev/null; stderr is captured up to 64KB into `<cwd>/installer.log`.
    static func runInstaller(path: String, args: [String], env: [String], cwd: String,
                             until deadline: ContinuousClock.Instant) throws -> Int32 {
        func checkDeadline() throws {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw installerTimeout }
        }
        try checkDeadline()
        var pipeFds: [Int32] = [-1, -1]
        guard pipe(&pipeFds) == 0 else { throw failed }
        var readFd = pipeFds[0]
        var writeFd = pipeFds[1]
        var logFd: Int32 = -1
        defer {
            if readFd >= 0 { close(readFd) }
            if writeFd >= 0 { close(writeFd) }
            if logFd >= 0 { close(logFd) }
        }
        guard fcntl(readFd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(writeFd, F_SETFD, FD_CLOEXEC) == 0 else { throw failed }
        let flags = fcntl(readFd, F_GETFL, 0)
        guard flags >= 0, fcntl(readFd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw failed }

        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw failed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attr) == 0 else { throw failed }
        defer { posix_spawnattr_destroy(&attr) }
        guard posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attr, 0) == 0 else { throw failed }
        if #available(macOS 26.0, *) {
            guard posix_spawn_file_actions_addchdir(&actions, cwd) == 0 else { throw failed }
        } else {
            guard posix_spawn_file_actions_addchdir_np(&actions, cwd) == 0 else { throw failed }
        }
        guard posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, writeFd, 2) == 0 else { throw failed }

        let argvStrings = ([path] + args).map { strdup($0) }
        let envStrings = env.map { strdup($0) }
        defer {
            for item in argvStrings { free(item) }
            for item in envStrings { free(item) }
        }
        guard !argvStrings.contains(where: { $0 == nil }),
              !envStrings.contains(where: { $0 == nil }) else { throw failed }
        var argv = argvStrings + [nil]
        var envp = envStrings + [nil]

        let logPath = URL(fileURLWithPath: cwd).appendingPathComponent("installer.log").path
        logFd = open(logPath, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard logFd >= 0 else { throw failed }

        var pid: pid_t = 0
        try checkDeadline()
        guard posix_spawn(&pid, path, &actions, &attr, &argv, &envp) == 0, pid > 0 else { throw failed }
        close(writeFd)
        writeFd = -1

        let maxLogBytes = 65536
        var loggedBytes = 0
        var buf = [UInt8](repeating: 0, count: 4096)
        func drainStderr() {
            while readFd >= 0 {
                let n = read(readFd, &buf, buf.count)
                if n > 0 {
                    if loggedBytes < maxLogBytes {
                        let toWrite = min(n, maxLogBytes - loggedBytes)
                        var offset = 0
                        while offset < toWrite {
                            let w = buf.withUnsafeBytes { raw in
                                write(logFd, raw.baseAddress!.advanced(by: offset), toWrite - offset)
                            }
                            if w > 0 { offset += w }
                            else if w < 0 && errno == EINTR { continue }
                            else { break }
                        }
                        loggedBytes += offset
                    }
                } else if n == 0 {
                    close(readFd)
                    readFd = -1
                    break
                } else {
                    if errno == EINTR { continue }
                    break
                }
            }
        }

        var waitStatus: Int32 = 0
        while true {
            drainStderr()
            let result = waitpid(pid, &waitStatus, WNOHANG)
            if result == pid {
                drainStderr()
                try checkDeadline()
                guard (waitStatus & 0x7f) == 0 else { throw failed }
                return (waitStatus >> 8) & 0xff
            }
            if result < 0 {
                if errno == EINTR { continue }
                throw failed
            }
            do {
                try checkDeadline()
            } catch {
                _ = kill(-pid, SIGTERM)
                let graceEnd = ContinuousClock.now.advanced(by: .seconds(2))
                var reaped = false
                while ContinuousClock.now < graceEnd {
                    drainStderr()
                    if !reaped {
                        let w = waitpid(pid, &waitStatus, WNOHANG)
                        if w == pid || (w < 0 && errno == ECHILD) { reaped = true }
                    }
                    if reaped && kill(-pid, 0) != 0 && errno == ESRCH { break }
                    usleep(20_000)
                }
                if !reaped || kill(-pid, 0) == 0 {
                    _ = kill(-pid, SIGKILL)
                    if !reaped {
                        while waitpid(pid, &waitStatus, 0) < 0 && errno == EINTR {}
                    }
                    let killEnd = ContinuousClock.now.advanced(by: .milliseconds(300))
                    while ContinuousClock.now < killEnd {
                        if kill(-pid, 0) != 0 && errno == ESRCH { break }
                        usleep(10_000)
                    }
                }
                drainStderr()
                throw error
            }
            usleep(20_000)
        }
    }
}
