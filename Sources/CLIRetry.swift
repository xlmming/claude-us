import Foundation

// Liming Code normally allows 20 s for --version. Reserve time for exec and
// the command itself. Nothing past the network preflight is ever retried.
enum CLIRetry {
    static let budget: Duration = .seconds(16)
    static let delays: [Duration] = [.milliseconds(400),.milliseconds(800)]
    static let perRound: TimeInterval = 5.8
    static let expired = CheckProcess.timeout

    static func run(until deadline:ContinuousClock.Instant,
                    validate:() throws -> Void,
                    attempt: (Int,TimeInterval) async throws -> Void) async throws {
        for i in 0...delays.count {
            try Task.checkCancellation()
            try validate()
            if i > 0 {
                let delay=delays[i-1]
                guard ContinuousClock.now.advanced(by:delay) < deadline else {throw expired}
                try await Task.sleep(for:delay)
                try Task.checkCancellation()
                try validate()
            }
            let remaining=ContinuousClock.now.duration(to:deadline).components
            let seconds=Double(remaining.seconds) + Double(remaining.attoseconds)/1e18
            guard seconds > 0 else {throw expired}
            do {
                try await attempt(i+1,min(perRound,seconds))
            } catch is TemporaryProbeFailure {
                try Task.checkCancellation()
                guard i < delays.count else {
                    throw Issue("连续 3 次未取得两份有效的出口结果，未启动。请检查网络后重试。")
                }
                continue
            }
            try Task.checkCancellation()
            try validate()
            guard ContinuousClock.now < deadline else {throw expired}
            return
        }
        throw expired
    }
}
