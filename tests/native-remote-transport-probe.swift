import Foundation

private typealias JSON = [String: Any]
private enum ProbeFailure: Error { case failed }
private func require(_ value: @autoclosure () -> Bool) throws {
    guard value() else { throw ProbeFailure.failed }
}
private func parse(_ body: Data) throws -> JSON {
    guard let result = try JSONSerialization.jsonObject(with: body) as? JSON else { throw ProbeFailure.failed }
    return result
}
private func encode(_ body: JSON) throws -> Data { try JSONSerialization.data(withJSONObject: body) }
private func makeScope(_ value: JSON) throws -> AxisPinnedRemoteScope {
    guard let endpoint = value["endpoint"] as? String,
          let fingerprint = value["tlsFingerprint"] as? String,
          let runtime = value["runtimeId"] as? String,
          let journal = value["journalId"] as? String else { throw ProbeFailure.failed }
    return try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: fingerprint, runtimeId: runtime, journalId: journal, allowTestLoopback: true)
}
private func send(_ transport: AxisPinnedRemoteTransport, _ method: String, _ path: String, body: JSON? = nil, token: String? = nil, timeout: TimeInterval = 5) async throws -> (Int, JSON) {
    let response = try await transport.request(method: method, path: path, body: try body.map(encode), bearer: token, timeout: timeout)
    return (response.status, try parse(response.body))
}
// Explicit fixture-owned identity/actor gates. The production-neutral native
// source is a single pinned request transport, not a session or Keychain layer.
private func verifyIdentity(_ transport: AxisPinnedRemoteTransport, scope: JSON, timeout: TimeInterval = 5) async throws {
    let (status, identity) = try await send(transport, "GET", "/api/remote/identity", timeout: timeout)
    try require(status == 200 && identity.count == 3 && identity["runtimeId"] as? String == scope["runtimeId"] as? String && identity["journalId"] as? String == scope["journalId"] as? String && identity["tlsFingerprint"] as? String == scope["tlsFingerprint"] as? String)
}
private func refused(_ operation: () async throws -> Void) async throws {
    do { try await operation() } catch { return }
    throw ProbeFailure.failed
}
private func invalidInput(_ operation: () async throws -> Void) async throws {
    do { try await operation() }
    catch AxisPinnedRemoteError.invalidInput { return }
    catch { throw ProbeFailure.failed }
    throw ProbeFailure.failed
}
private func emit(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }

@main struct NativeRemoteTransportProbe {
    static func main() async {
        var stage = "load"
        do {
            try require(CommandLine.arguments.count == 2)
            let fixture = try parse(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
            guard let mode = fixture["mode"] as? String, let scopeJSON = fixture["scope"] as? JSON else { throw ProbeFailure.failed }
            if mode == "invalidScope" {
                stage = "invalid scope"
                try await refused { _ = try makeScope(scopeJSON) }
                emit("PASS native transport fixture")
                return
            }
            let scope = try makeScope(scopeJSON)
            let transport = AxisPinnedRemoteTransport(scope: scope)
            defer { transport.close() }
            let timeout = (fixture["timeoutMs"] as? Double ?? 5000) / 1000
            if mode == "rejectOpen" {
                stage = "reject pinned public identity"
                try await refused { try await verifyIdentity(transport, scope: scopeJSON, timeout: timeout) }
            } else if mode == "rejectDirectPair" {
                stage = "reject pinned sensitive request"
                guard let invitation = fixture["invitation"] as? JSON else { throw ProbeFailure.failed }
                try await refused { _ = try await send(transport, "POST", "/api/remote/pair", body: ["invitation": invitation, "name": "Native synthetic phone"], timeout: timeout) }
            } else if mode == "stallTimeout" || mode == "stallCancel" {
                let afterIdentity = fixture["afterIdentity"] as? Bool ?? false
                if afterIdentity {
                    stage = "verify original identity"
                    try await verifyIdentity(transport, scope: scopeJSON)
                }
                let path = afterIdentity ? "/api/remote/pair" : "/api/remote/identity"
                let method = afterIdentity ? "POST" : "GET"
                var payload: JSON? = nil
                if afterIdentity {
                    guard let invitation = fixture["invitation"] as? JSON else { throw ProbeFailure.failed }
                    payload = ["invitation": invitation, "name": "Native synthetic phone"]
                }
                let body = payload
                stage = "stalled native TLS"
                let started = Date()
                if mode == "stallTimeout" {
                    try await refused { _ = try await send(transport, method, path, body: body, timeout: timeout) }
                    try require(Date().timeIntervalSince(started) >= timeout * 0.6 && Date().timeIntervalSince(started) <= timeout + 0.9)
                } else {
                    let task = Task { try await send(transport, method, path, body: body, timeout: 5) }
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    transport.close()
                    try await refused { _ = try await task.value }
                    try require(Date().timeIntervalSince(started) <= timeout + 0.9)
                }
                emit("TERMINATION_OBSERVED")
                // Node must witness peer FD closure long before process exit.
                try await Task.sleep(nanoseconds: 1_600_000_000)
            } else if mode == "rejectPair" {
                stage = "verify public identity and reject unsafe pair"
                guard let invitation = fixture["invitation"] as? JSON else { throw ProbeFailure.failed }
                try await refused {
                    try await verifyIdentity(transport, scope: scopeJSON, timeout: timeout)
                    // Revalidate public identity just before sending a secret.
                    if fixture["freshIdentity"] as? Bool == true { try await verifyIdentity(transport, scope: scopeJSON, timeout: timeout) }
                    let (status, _) = try await send(transport, "POST", "/api/remote/pair", body: ["invitation": invitation, "name": "Native synthetic phone"], timeout: timeout)
                    try require(status == 201)
                }
            } else if mode == "route" {
                stage = "reject admin route and closed transport"
                guard let token = fixture["token"] as? String else { throw ProbeFailure.failed }
                try await verifyIdentity(transport, scope: scopeJSON)
                try await refused { _ = try await send(transport, "POST", "/api/host/stop", body: [:], token: token) }
                transport.close()
                try await refused { _ = try await send(transport, "GET", "/api/state", token: token) }
            } else if mode == "history" {
                stage = "history identity"
                try await verifyIdentity(transport, scope: scopeJSON)
                guard let invitation = fixture["invitation"] as? JSON,
                      let session = fixture["sessionId"] as? String else { throw ProbeFailure.failed }
                stage = "history pair"
                let (pairStatus, paired) = try await send(transport, "POST", "/api/remote/pair",
                    body: ["invitation": invitation, "name": "Native synthetic history"], timeout: timeout)
                guard pairStatus == 201, let token = paired["token"] as? String,
                      let actor = paired["device"] as? JSON,
                      let actorId = actor["id"] as? String else { throw ProbeFailure.failed }
                stage = "history state"
                let statePath = "/api/state?sessionId=\(session)"
                let (stateStatus, before) = try await send(transport, "GET", statePath, token: token)
                guard stateStatus == 200, (before["device"] as? JSON)?["id"] as? String == actorId,
                      let workspace = before["workbench"] as? JSON,
                      let latest = workspace["messages"] as? [JSON], latest.count == 100,
                      let firstSeq = latest.first?["seq"] as? Int else { throw ProbeFailure.failed }
                let base = "/api/sessions/\(session)/history"
                stage = "history maximum boundary"
                let (maxStatus, maxPage) = try await send(transport, "GET", base + "?beforeSeq=9007199254740991&limit=50", token: token)
                guard maxStatus == 200, maxPage["sessionId"] as? String == session,
                      let maxMessages = maxPage["messages"] as? [JSON], maxMessages.count == 50 else { throw ProbeFailure.failed }
                try require(maxMessages.compactMap { $0["seq"] as? Int } == latest.suffix(50).compactMap { $0["seq"] as? Int })
                stage = "history older pages"
                var cursor = firstSeq
                var older = [JSON]()
                var pages = 0
                while true {
                    pages += 1
                    try require(pages <= 3)
                    let path = base + "?beforeSeq=\(cursor)&limit=5"
                    let (status, page) = try await send(transport, "GET", path, token: token)
                    guard status == 200, page["sessionId"] as? String == session,
                          let messages = page["messages"] as? [JSON],
                          let hasMore = page["hasMore"] as? Bool else { throw ProbeFailure.failed }
                    try require(messages.count <= 5)
                    var previous = 0
                    for message in messages {
                        guard let seq = message["seq"] as? Int else { throw ProbeFailure.failed }
                        try require(message["sessionId"] as? String == session && seq > previous && seq < cursor)
                        previous = seq
                    }
                    older.insert(contentsOf: messages, at: 0)
                    if !hasMore {
                        try require(page["nextBeforeSeq"] is NSNull)
                        break
                    }
                    guard let next = page["nextBeforeSeq"] as? Int, let earliest = messages.first?["seq"] as? Int else { throw ProbeFailure.failed }
                    try require(next == earliest && next < cursor)
                    cursor = next
                }
                let complete = older + latest
                let seqs = complete.compactMap { $0["seq"] as? Int }
                try require(pages == 3 && complete.count == 113 && seqs.count == 113 &&
                            Set(seqs).count == 113 && seqs.sorted() == seqs &&
                            complete.allSatisfy { $0["sessionId"] as? String == session })
                stage = "history minimum boundary"
                let (minStatus, minPage) = try await send(transport, "GET", base + "?beforeSeq=1&limit=1", token: token)
                try require(minStatus == 200 && (minPage["messages"] as? [JSON])?.isEmpty == true &&
                            minPage["hasMore"] as? Bool == false && minPage["nextBeforeSeq"] is NSNull)
                stage = "history missing session"
                let (missing, _) = try await send(transport, "GET", "/api/sessions/not-existing/history?beforeSeq=1&limit=1", token: token)
                try require(missing == 404)
                stage = "history invalid input"
                let good = base + "?beforeSeq=1&limit=1"
                for path in [base, base + "?limit=1&beforeSeq=1",
                             base + "?beforeSeq=0&limit=1", base + "?beforeSeq=01&limit=1",
                             base + "?beforeSeq=9007199254740992&limit=1",
                             base + "?beforeSeq=%31&limit=1", good + "&limit=2",
                             good + "#fragment", base + "?beforeSeq=1&limit=51",
                             "/api/sessions/%61/history?beforeSeq=1&limit=1"] {
                    try await invalidInput { _ = try await send(transport, "GET", path, token: token) }
                }
                try await invalidInput { _ = try await send(transport, "GET", good) }
                try await invalidInput { _ = try await send(transport, "GET", good, token: "invalid") }
                try await invalidInput { _ = try await send(transport, "GET", good, body: [:], token: token) }
                try await invalidInput { _ = try await send(transport, "POST", good, body: [:], token: token) }
                stage = "history no mutation"
                let (afterStatus, after) = try await send(transport, "GET", statePath, token: token)
                try require(afterStatus == 200 && before["sequence"] as? Int == after["sequence"] as? Int)
            } else if mode == "good" {
                stage = "verify identity"
                try await verifyIdentity(transport, scope: scopeJSON)
                guard let invitation = fixture["invitation"] as? JSON, let actions = fixture["actions"] as? [JSON], actions.count == 2,
                      let decisionIds = fixture["decisionIds"] as? [String], decisionIds.count == 2,
                      let sessionId = fixture["sessionId"] as? String, let message = fixture["message"] as? JSON,
                      let messageDigest = fixture["messageDigest"] as? String else { throw ProbeFailure.failed }
                stage = "pair"
                let pairBody: JSON = ["invitation": invitation, "name": "Native synthetic phone"]
                let (pairStatus, paired) = try await send(transport, "POST", "/api/remote/pair", body: pairBody)
                guard pairStatus == 201, let token = paired["token"] as? String, let device = paired["device"] as? JSON, let actorId = device["id"] as? String else { throw ProbeFailure.failed }
                try require(actorId.hasPrefix("remote-") && device["role"] as? String == "approver")
                let (replayStatus, _) = try await send(transport, "POST", "/api/remote/pair", body: pairBody)
                try require(replayStatus == 401)
                stage = "actor and message"
                let (stateStatus, state) = try await send(transport, "GET", "/api/state?sessionId=\(sessionId)", token: token)
                try require(stateStatus == 200 && (state["device"] as? JSON)?["id"] as? String == actorId)
                let (messageStatus, _) = try await send(transport, "POST", "/api/sessions/\(sessionId)/messages", body: message, token: token)
                try require(messageStatus == 201)
                var decisions = [JSON]()
                for (i, action) in actions.enumerated() {
                    stage = "decision \(i)"
                    guard let id = action["id"] as? String, let revision = action["revision"], let digest = action["digest"] else { throw ProbeFailure.failed }
                    let body: JSON = ["decisionId": decisionIds[i], "revision": revision, "digest": digest, "choice": i == 0 ? "reject" : "approve"]
                    let (status, result) = try await send(transport, "POST", "/api/actions/\(id)/decisions", body: body, token: token)
                    try require(status == 200 && result["effectCount"] as? Int == i && result["decidedBy"] as? String == actorId)
                    var recovery = body; recovery["type"] = "decision"; recovery["actionId"] = id; decisions.append(recovery)
                }
                stage = "reopen and receipt"
                transport.close()
                let reconnect = AxisPinnedRemoteTransport(scope: scope)
                defer { reconnect.close() }
                try await verifyIdentity(reconnect, scope: scopeJSON)
                let (reconnectStatus, reconnectState) = try await send(reconnect, "GET", "/api/state", token: token)
                try require(reconnectStatus == 200 && (reconnectState["device"] as? JSON)?["id"] as? String == actorId)
                for (i, recovery) in decisions.enumerated() {
                    let (status, body) = try await send(reconnect,"POST","/api/recovery/lookup", body: recovery, token: token)
                    try require(status == 200 && body["state"] as? String == "committed" && (body["result"] as? JSON)?["effectCount"] as? Int == i)
                }
                let (status, receipt) = try await send(reconnect,"POST","/api/recovery/lookup",body:["type":"workspace","requestId":message["requestId"]!,"kind":"message","target":sessionId,"digest":messageDigest],token:token)
                try require(status == 200 && receipt["state"] as? String == "committed")
            } else { throw ProbeFailure.failed }
            emit("PASS native transport fixture")
        } catch {
            // Avoid printing any errors or data derived from fixture secrets.
            FileHandle.standardError.write(Data(("FAIL native transport fixture at " + stage + "\n").utf8))
            exit(1)
        }
    }
}
