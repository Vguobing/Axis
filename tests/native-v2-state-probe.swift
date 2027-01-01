// Disposable loopback proof, never referenced by the app or channel.
import Foundation

private enum Failure: Error { case invalid }
private typealias JSON = [String: Any]
private func require(_ condition: @autoclosure () -> Bool) throws {
    guard condition() else { throw Failure.invalid }
}
private func object(_ data: Data) throws -> JSON {
    guard let value = try JSONSerialization.jsonObject(with: data) as? JSON else { throw Failure.invalid }
    return value
}
private func rejected(_ action: () async throws -> Void) async throws {
    do { try await action() } catch AxisPinnedRemoteError.invalidInput { return }
    throw Failure.invalid
}

@main private struct Probe {
    static func main() async {
        var stage = "fixture"
        do {
            try require(CommandLine.arguments.count == 2)
            let file = URL(fileURLWithPath: CommandLine.arguments[1])
            let fixture = try object(Data(contentsOf: file))
            guard let s = fixture["scope"] as? JSON,
                  let endpoint = s["endpoint"] as? String,
                  let pin = s["tlsFingerprint"] as? String,
                  let runtime = s["runtimeId"] as? String,
                  let journal = s["journalId"] as? String,
                  let token = fixture["token"] as? String,
                  let session = fixture["sessionId"] as? String,
                  let actor = fixture["actorId"] as? String,
                  let mode = fixture["mode"] as? String else { throw Failure.invalid }
            let scope = try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: pin, runtimeId: runtime, journalId: journal, allowTestLoopback: true)
            if mode == "evidence" || mode == "evidence-revoked" {
                stage = "actor evidence"
                guard let name=fixture["name"] as? String,let created=fixture["createdAt"] as? Int64,
                      let issued=fixture["credentialIssuedAt"] as? Int64,let expires=fixture["expiresAt"] as? Int64 else{throw Failure.invalid}
                let receipt=AxisNativeEnrollmentReceipt(scope:scope,actorId:actor,name:name,bearer:token,createdAt:created,credentialIssuedAt:issued,expiresAt:expires)
                let verifier=AxisNativeVerifiedActorState(receipt:receipt)
                do{
                    let evidence=try await verifier.verify(selectedSession:session)
                    try require(mode=="evidence" && evidence.scope==scope && evidence.actorId==actor && evidence.name==name && evidence.serverTime>=issued)
                }catch AxisVerifiedActorFailure.remoteDenied{
                    try require(mode=="evidence-revoked")
                }
                do{_ = try await verifier.verify();throw Failure.invalid}
                catch AxisVerifiedActorFailure.stateDenied{}
                print("PASS v2 state fixture");return
            }
            if mode == "workbench"{
                let wire=AxisPinnedRemoteTransport(scope:scope,lane:.workbenchReadV2)
                defer{wire.close()}
                stage="workbench grammar"
                for path in ["/api/remote/pair-v2","/api/remote/renewal/start-v1","/api/recovery/lookup","/api/actions/a/decisions","/api/sessions/s/messages"]{
                    try await rejected{_ = try await wire.request(method:"POST",path:path,body:Data("{}".utf8),bearer:token)}
                }
                for path in ["/api/sessions/s/history?limit=1&beforeSeq=2","/api/sessions/s/history?beforeSeq=0&limit=1","/api/sessions/s/history?beforeSeq=2&limit=51","/api/state?sessionId=s&extra=1"]{
                    try await rejected{_ = try await wire.request(method:"GET",path:path,bearer:token)}
                }
                try await rejected{_ = try await wire.request(method:"GET",path:"/api/remote/credential-v1")}
                try await rejected{_ = try await wire.request(method:"GET",path:"/api/identity",bearer:token)}
                stage="workbench wire"
                let h=try object(try await wire.request(method:"GET",path:"/api/health").body)
                try require(h["capabilities"] as? [String]==["history-v1","enrollment-v2","credential-renewal-v1"])
                let id=try object(try await wire.request(method:"GET",path:"/api/remote/identity").body)
                try require(id["runtimeId"] as? String==runtime && id["journalId"] as? String==journal)
                let status=try object(try await wire.request(method:"GET",path:"/api/remote/credential-v1",bearer:token).body)
                try require(status["actor"] as? String==actor && status["generation"] as? Int64==1)
                let state=try object(try await wire.request(method:"GET",path:"/api/state?sessionId="+session,bearer:token).body)
                guard let w=state["workbench"] as? JSON,let messages=w["messages"] as? [JSON],
                      let cursor=messages.last?["seq"] as? Int64,cursor>1 else{throw Failure.invalid}
                let response=try await wire.request(method:"GET",path:"/api/sessions/\(session)/history?beforeSeq=\(cursor)&limit=1",bearer:token)
                let history=try object(response.body)
                try require(response.status==200 && history["sessionId"] as? String==session && (history["messages"] as? [JSON])?.count==1)
                try response.body.write(to:file.deletingPathExtension().appendingPathExtension("history"),options:.atomic)
                print("PASS v2 state fixture");return
            }
            let transport = AxisPinnedRemoteTransport(scope: scope, lane: .authenticatedReadV2)
            defer { transport.close() }
            stage = "route grammar"
            for path in ["/api/remote/pair", "/api/remote/pair-v2", "/api/remote/bind-legacy-v2", "/api/recovery/lookup", "/api/actions/a/decisions", "/api/sessions/s/messages"] {
                try await rejected { _ = try await transport.request(method: "POST", path: path, body: Data("{}".utf8), bearer: token) }
            }
            for path in ["/api/state/", "/api/state?sessionId=", "/api/state?sessionId=a%2Db", "/api/state?sessionId=a&extra=1",
                         "/api/sessions/s/history?beforeSeq=1&limit=1"] {
                try await rejected { _ = try await transport.request(method: "GET", path: path, bearer: token) }
            }
            try await rejected { _ = try await transport.request(method: "GET", path: "/api/state") }
            try await rejected { _ = try await transport.request(method: "GET", path: "/api/state", bearer: "not-canonical") }
            try await rejected { _ = try await transport.request(method: "GET", path: "/api/health", bearer: token) }
            try await rejected { _ = try await transport.request(method: "GET", path: "/api/state", body: Data("{}".utf8), bearer: token) }
            stage = "health"
            let health: AxisPinnedRemoteResponse
            do { health = try await transport.request(method: "GET", path: "/api/health") }
            catch { try require(mode == "wrong-pin"); print("PASS v2 state fixture"); return }
            let h = try object(health.body)
            if mode == "v1" {
                try require(h["transport"] as? String == "synthetic-remote-tls-v1")
                print("PASS v2 state fixture"); return
            }
            try require(health.status == 200 && h.count == 3 && h["ok"] as? Bool == true &&
                        h["transport"] as? String == "synthetic-remote-tls-v2" &&
                        h["capabilities"] as? [String] == ["history-v1","enrollment-v2"])
            stage = "identity"
            let identity = try await transport.request(method: "GET", path: "/api/remote/identity")
            let i = try object(identity.body)
            let matching = identity.status == 200 && i.count == 3 &&
                i["runtimeId"] as? String == runtime && i["journalId"] as? String == journal && i["tlsFingerprint"] as? String == pin
            if mode == "wrong-journal" {
                try require(!matching); print("PASS v2 state fixture"); return
            }
            try require(matching)
            stage = "state"
            let state = try await transport.request(method: "GET", path: "/api/state?sessionId=" + session, bearer: token)
            if mode == "revoked" || mode == "legacy" {
                try require(state.status == 401)
                print("PASS v2 state fixture"); return
            }
            try require(mode == "success" && state.status == 200)
            let snapshot = try object(state.body)
            let device = snapshot["device"] as? JSON, work = snapshot["workbench"] as? JSON
            try require(device?["id"] as? String == actor && device?["role"] as? String == "approver")
            try require(work?["selectedSessionId"] as? String == session && work?["mode"] as? String == "scripted-demo")
            // Exact original UTF-8 bytes, private temporary test directory only.
            try state.body.write(to: file.deletingPathExtension().appendingPathExtension("state"), options: .atomic)
            try health.body.write(to: file.deletingPathExtension().appendingPathExtension("health"), options: .atomic)
            try identity.body.write(to: file.deletingPathExtension().appendingPathExtension("identity"), options: .atomic)
            print("PASS v2 state fixture")
        } catch {
            FileHandle.standardError.write(Data("FAIL v2 state fixture at \(stage)\n".utf8)); exit(1)
        }
    }
}
