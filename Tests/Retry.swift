import Foundation

let expected="192.0.2.27"
let good=ProbeReply.address(expected)
let wrong=ProbeReply.address("198.51.100.3")
typealias Pair=(ProbeReply,ProbeReply)
enum Verdict { case allowed, rejected, mismatch, exhausted }

@main struct RetryTests {
    static func example(_ title:String,_ replies:[Pair],expect:Verdict) async throws {
        var calls=0
        var result=Verdict.allowed
        do {
            try await CLIRetry.run(until:.now.advanced(by:CLIRetry.budget),validate:{}) { index,seconds in
                precondition(index==calls+1 && index<=replies.count && seconds>0 && seconds<=CLIRetry.perRound)
                calls=index
                let values=replies[index-1]
                try await requireBoth(expected) { site in
                    if site == .cloudflare { try? await Task.sleep(for:.milliseconds(10)) }
                    return site == .aws ? values.0 : values.1
                }
            }
        } catch let issue as Issue {
            result=issue.message.contains("不符") ? .mismatch : issue.message.contains("连续 3") ? .exhausted : .rejected
        }
        precondition(result==expect && calls==replies.count,title)
        print("PASS",title,"rounds",calls)
    }
    static func main() async throws {
        let reset=ProbeReply.transport(URLError(.networkConnectionLost))
        let timeout=ProbeReply.transport(URLError(.timedOut))
        let tls=ProbeReply.transport(URLError(.secureConnectionFailed))
        precondition(reset == .transient && timeout == .transient && tls == .transient)
        for e in [URLError.Code.serverCertificateUntrusted,.serverCertificateHasUnknownRoot,.serverCertificateHasBadDate,.cancelled,.badURL,.userAuthenticationRequired] {
            precondition(ProbeReply.transport(URLError(e)) == .rejected)
        }
        func parse(_ status:Int, headers:[String:String]?=nil, body:String="",site:Endpoint = .aws) -> ProbeReply {
            .response(site, Data(body.utf8), HTTPURLResponse(url:site.url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!)
        }
        precondition(parse(200,body:expected+"\n") == good)
        precondition(parse(200,body:"<html>error</html>\nsecond\n",site:.aws) == .rejected)
        precondition(parse(200,body:"ip="+expected+"\n",site:.cloudflare) == good)
        precondition(parse(200,body:"ip="+expected+"\nip="+expected+"\n",site:.cloudflare) == .rejected)
        precondition(parse(429) == .rejected && parse(302) == .rejected && parse(403) == .rejected)
        precondition(parse(503,headers:["Retry-After":"90"]) == .rejected)
        precondition(parse(503) == .transient && parse(504) == .transient)
        print("PASS transport, trust, HTTP and payload classification")
        try await example("fast path",[(good,good)],expect:.allowed)
        try await example("single timeout",[(timeout,good),(good,good)],expect:.allowed)
        try await example("both TLS resets then one 503",[(tls,reset),(good,parse(503)),(good,good)],expect:.allowed)
        try await example("no reuse of partial successes",[(good,timeout),(timeout,good),(good,reset)],expect:.exhausted)
        try await example("mismatch despite peer timeout",[(timeout,wrong)],expect:.mismatch)
        try await example("mismatch while retrying",[(reset,reset),(wrong,good)],expect:.mismatch)
        try await example("malformed answer",[(good,parse(200,body:"",site:.cloudflare))],expect:.rejected)
        var calls=0
        do {
            try await CLIRetry.run(until:.now.advanced(by:.seconds(3)),validate:{
                if calls > 0 {throw Issue("network changed")}
            }) { _,_ in calls+=1; throw TemporaryProbeFailure() }
            fatalError()
        } catch let e as Issue {precondition(e.message=="network changed" && calls==1)}
        print("PASS change between attempts")
        do {
            try await CLIRetry.run(until:.now.advanced(by:.milliseconds(50)),validate:{}) { n,seconds in
                precondition(n==1 && seconds<0.051)
                throw TemporaryProbeFailure()
            }
            fatalError()
        } catch let e as Issue {precondition(e == CLIRetry.expired)}
        do {
            try await CLIRetry.run(until:.now.advanced(by:.milliseconds(35)),validate:{}) { _,_ in
                try await Task.sleep(for:.milliseconds(70))
            }
            fatalError()
        } catch let e as Issue {precondition(e == CLIRetry.expired)}
        print("PASS deadline and rejection of late success")
        let cancelled=Task {
            try await CLIRetry.run(until:.now.advanced(by:.seconds(4)),validate:{}) { n,_ in
                precondition(n==1); throw TemporaryProbeFailure()
            }
        }
        try await Task.sleep(for:.milliseconds(80))
        cancelled.cancel()
        do {try await cancelled.value; fatalError()} catch is CancellationError {}
        print("PASS cancellation during backoff")
        let old=try JSONDecoder().decode(CodeResult.self,from:Data(#"{"at":0,"version":"2.1.358"}"#.utf8))
        precondition(old.attempts==nil)
        print("PASS 3.0 state compatibility")
    }
}
