import Foundation
private typealias JSON = [String: Any]
private enum Failure: Error { case invalid }
private func require(_ v: @autoclosure () -> Bool) throws { if !v() { throw Failure.invalid } }
private func parse(_ data: Data) throws -> JSON { guard let v = try JSONSerialization.jsonObject(with: data) as? JSON else { throw Failure.invalid }; return v }
@main struct Probe {
    static func main() async {
        do {
            try require(CommandLine.arguments.count == 2)
            let cfg = try parse(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
            guard let scope = cfg["remoteScope"] as? JSON, let endpoint = scope["endpoint"] as? String,
                let pin = scope["tlsFingerprint"] as? String, let runtime = scope["runtimeId"] as? String,
                let journal = scope["journalId"] as? String, let token = cfg["phoneToken"] as? String,
                let actor = cfg["phoneId"] as? String, let session = cfg["sessionId"] as? String,
                let expected = cfg["expected"] as? [JSON], let sequence = cfg["eventSequence"] as? Int,
                let wrongToken = cfg["wrongToken"] as? String else { throw Failure.invalid }
            let pinned = try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: pin, runtimeId: runtime, journalId: journal, allowTestLoopback: true)
            let transport=AxisPinnedRemoteTransport(scope:pinned)
            defer { transport.close() }
            func read(_ path: String, _ bearer: String?=nil) async throws -> (Int,JSON) {
                let r=try await transport.request(method:"GET",path:path,body:nil,bearer:bearer,timeout:5)
                return (r.status,try parse(r.body))
            }
            let (identityStatus,identity)=try await read("/api/remote/identity")
            try require(identityStatus==200 && identity.count==3 && identity["runtimeId"] as? String==runtime && identity["journalId"] as? String==journal && identity["tlsFingerprint"] as? String==pin)
            let (healthStatus,health)=try await read("/api/health")
            try require(healthStatus==200 && health["capabilities"] as? [String]==["history-v1"])
            let (stateStatus,state)=try await read("/api/state?sessionId=\(session)",token)
            guard stateStatus==200, (state["device"] as? JSON)?["id"] as? String==actor,
                (state["device"] as? JSON)?["role"] as? String=="approver", state["sequence"] as? Int==sequence,
                let wb=state["workbench"] as? JSON, wb["selectedSessionId"] as? String==session,
                wb["modelCalls"] as? Int==0, (wb["projects"] as? [JSON])?.count==1, (wb["sessions"] as? [JSON])?.count==1,
                let latest=wb["messages"] as? [JSON],latest.count==100,let first=latest.first?["seq"] as? Int else {throw Failure.invalid}
            var cursor=first,older=[JSON]()
            for _ in 0..<100 {
                let (s,p)=try await read("/api/sessions/\(session)/history?beforeSeq=\(cursor)&limit=5",token)
                guard s==200,p.count==4,p["sessionId"] as? String==session,let rows=p["messages"] as? [JSON],rows.count<=5,
                    let more=p["hasMore"] as? Bool else {throw Failure.invalid}
                var prev=0
                for row in rows {guard let seq=row["seq"] as? Int,seq>prev,seq<cursor,row["sessionId"] as? String==session else {throw Failure.invalid};prev=seq}
                older.insert(contentsOf:rows,at:0)
                if !more {try require(p["nextBeforeSeq"] is NSNull);break}
                guard rows.count==5,let next=p["nextBeforeSeq"] as? Int,next==rows.first?["seq"] as? Int,next<cursor else {throw Failure.invalid};cursor=next
            }
            let all=older+latest;try require(all.count==expected.count)
            for (a,b) in zip(all,expected) {try require(a["id"] as? String==b["id"] as? String && a["seq"] as? Int==b["seq"] as? Int && a["body"] as? String==b["body"] as? String)}
            let seqs=all.compactMap{$0["seq"] as? Int};try require(seqs.count==all.count && Set(seqs).count==seqs.count && seqs==seqs.sorted())
            let (foreign,_)=try await read("/api/sessions/foreign-session/history?beforeSeq=10&limit=5",token);try require(foreign==404)
            let (againStatus,again)=try await read("/api/state",token);try require(againStatus==200 && again["sequence"] as? Int==sequence)
            let (bad,_)=try await read("/api/state",wrongToken);try require(bad==401)
            let wrongPin=try AxisPinnedRemoteScope(endpoint:endpoint,tlsFingerprint:String(repeating:"f",count:64),runtimeId:runtime,journalId:journal,allowTestLoopback:true)
            let rejected=AxisPinnedRemoteTransport(scope:wrongPin);defer{rejected.close()}
            var refused=false;do{_ = try await rejected.request(method:"GET",path:"/api/remote/identity",body:nil,bearer:nil,timeout:5)}catch{refused=true};try require(refused)
            print("PASS actual iOS pinned transport macOS CLI native publication fixture")
        } catch { FileHandle.standardError.write(Data("FAIL native history fixture\n".utf8));exit(1) }
    }
}
