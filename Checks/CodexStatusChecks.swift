import Foundation
import OnlookSwitchCore

func checkCodexStatus() async throws {
    // Pre-seed short replies to test framing, including several lines in a single read.
    // The request pipe is also inspected: no login, generation or raw authentication RPC.
    let home = URL(filePath: "/tmp", directoryHint: .isDirectory)
    let hello = #"{"id":1,"result":{"codexHome":"/private/tmp"}}"#
    let signedIn = #"{"id":2,"result":{"account":{"type":"chatgpt","email":"user@example.test","planType":"plus"},"requiresOpenaiAuth":true,"workspaceRouting":{"chatgptAccountId":"A"}}}"#
    let secret = "sk-synthetic-sensitive-value"
    let failed = #"{"id":3,"error":{"code":-1,"message":"sk-synthetic-sensitive-value"}}"#
    let weekly = #"{"usedPercent":100,"windowDurationMins":10080}"#
    let hourly = #"{"usedPercent":0,"windowDurationMins":300}"#

    func query(_ replies: [String], calls: [String], keepOpen: Bool = false,
               cancelled: () -> Bool = { false }) throws -> CodexStatus {
        let request = Pipe(), response = Pipe()
        try response.fileHandleForWriting.write(contentsOf: Data((replies.joined(separator: "\n") + "\n").utf8))
        if !keepOpen { try response.fileHandleForWriting.close() }
        defer {
            try! request.fileHandleForWriting.close()
            let bytes = (try? request.fileHandleForReading.readToEnd()) ?? Data()
            let messages = bytes.split(separator: 10).map { try! JSONSerialization.jsonObject(with: $0) as! [String: Any] }
            precondition(messages.compactMap { $0["method"] as? String } == calls)
            for m in messages where m["method"] as? String == "account/read" {
                precondition((m["params"] as? [String: Bool])?["refreshToken"] == false)
            }
            precondition(!String(decoding: bytes, as: UTF8.self).contains(secret))
        }
        return try CodexStatus.exchange(home: home, writer: request.fileHandleForWriting,
                                        reader: response.fileHandleForReading, timeout: .milliseconds(100), cancelled: cancelled)
    }
    let accountCalls = ["initialize", "initialized", "account/read"]
    let allCalls = accountCalls + ["account/rateLimits/read"]
    func status(_ limits: String) throws -> CodexStatus {
        let reply = #"{"id":3,"result":\#(limits)}"#
        return try query([hello, #"{"method":"notification","params":{}}"#, signedIn, reply], calls: allCalls)
    }
    let valid = try status(#"{"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":\#(weekly),"secondary":\#(hourly)}},"rateLimits":{"limitId":"other"},"accountId":"A"}"#)
    precondition(valid.login == "user@example.test" && valid.quota?.longRemaining == 0 && valid.quota?.shortRemaining == 100)
    let weeklyOnly = try status(#"{"rateLimits":{"primary":\#(weekly),"secondary":null},"rateLimitsByLimitId":null}"#)
    precondition(weeklyOnly.quota?.longRemaining == 0 && weeklyOnly.quota?.shortRemaining == nil)
    let partial = try status(#"{"rateLimits":{"primary":{"windowDurationMins":300,"usedPercent":32},"secondary":{"windowDurationMins":10080,"usedPercent":null}}}"#)
    precondition(partial.quota?.shortRemaining == 68 && partial.quota?.longRemaining == nil)
    for invalid in [
        #"{"rateLimits":{"primary":{"usedPercent":101,"windowDurationMins":300}}}"#,
        #"{"rateLimits":{"primary":{"usedPercent":80,"windowDurationMins":null}}}"#,
        #"{"rateLimits":{"primary":\#(hourly),"secondary":\#(hourly)}}"#,
        #"{"rateLimits":{"limitId":"other","primary":\#(weekly)}}"#,
        #"{"rateLimitsByLimitId":{"other":{}},"rateLimits":{"primary":\#(weekly)}}"#,
        #"{"accountId":"B","rateLimits":{"primary":\#(weekly)}}"#,
        #"{"rateLimits":null}"#
    ] {
        let result = try status(invalid)
        precondition(result.login == valid.login && result.quota == nil && result.quotaNote != nil)
    }
    for (account, label) in [("null", "未登录"), (#"{"type":"apiKey"}"#, "API Key")] {
        let result = try query([hello, #"{"id":2,"result":{"account":\#(account),"requiresOpenaiAuth":true}}"#], calls: accountCalls)
        precondition(result.login == label && result.quota == nil && result.quotaNote != nil)
    }
    let refusal = try query([hello, signedIn, failed], calls: allCalls)
    precondition(refusal.login == valid.login && refusal.quota == nil && !String(describing: refusal).contains(secret))
    let malformed = signedIn.replacingOccurrences(of: "user@example.test", with: secret)
    let masked = try query([hello, malformed, failed], calls: allCalls)
    precondition(!String(describing: masked).contains(secret))
    for wrong in [#"{"id":1,"result":{"codexHome":"/mock/other"}}"#, #"{"id":1,"error":{"message":"sk-synthetic-sensitive-value"}}"#, "not-json"] {
        do {
            _ = try query([wrong], calls: ["initialize"])
            preconditionFailure("Wrong home, failure or malformed response was accepted")
        } catch { precondition(!error.localizedDescription.contains(secret)) }
    }
    let start = ContinuousClock.now
    let timedOut = try query([hello, signedIn], calls: allCalls, keepOpen: true)
    precondition(timedOut.login == valid.login && timedOut.quota == nil && timedOut.quotaNote?.contains("超时") == true)
    precondition(start.duration(to: .now) < .seconds(2))
    let eof = try query([hello, signedIn], calls: allCalls)
    precondition(eof.login == valid.login && eof.quota == nil)
    do {
        _ = try query([hello], calls: [], cancelled: { true })
        preconditionFailure("Cancelled request proceeded")
    } catch is CancellationError {}
    let broken = Pipe(), silent = Pipe()
    try broken.fileHandleForReading.close()
    do {
        _ = try CodexStatus.exchange(home: home, writer: broken.fileHandleForWriting, reader: silent.fileHandleForReading,
                                     timeout: .milliseconds(100))
        preconditionFailure("Write to a closed pipe succeeded")
    } catch { precondition(!error.localizedDescription.contains(secret)) }
    print("Codex status checks passed (isolated pipes)")
}
