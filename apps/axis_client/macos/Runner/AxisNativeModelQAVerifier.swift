// Native-only disposable QA proof. No production channel wiring, remembered
// credential, URLSession/proxy, DNS, external endpoint, shell, or model call.
// The fixed status POST is read-only and follows fresh anonymous HMAC proof.
import AppKit
import Foundation
import CryptoKit
import Security
import Darwin

enum AxisNativeQAProofPhase { case availability, launch }
private enum NativeQAProofError: Error { case unavailable }
private func vHex(_ x:String)->Bool {
    x.utf8.count==64 && x.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}
}
private func vCanonical(_ p:String)->String? {
    guard let value=realpath(p,nil) else{return nil};defer{free(value)}
    return String(cString:value)
}
private func vIdentity(_ s:stat)->String {
    [String(s.st_dev),String(s.st_ino),String(s.st_uid),String(s.st_mode),String(s.st_nlink),String(s.st_size),
     String(s.st_mtimespec.tv_sec),String(s.st_mtimespec.tv_nsec),String(s.st_ctimespec.tv_sec),
     String(s.st_ctimespec.tv_nsec),String(s.st_birthtimespec.tv_sec),String(s.st_birthtimespec.tv_nsec)].joined(separator:":")
}
private func vStat(_ p:String)throws->stat {
    var s=stat();guard lstat(p,&s)==0,vCanonical(p)==p,s.st_uid==getuid(),s.st_ino>0
    else{throw NativeQAProofError.unavailable};return s
}
private func vToken(_ bytes:Data)->String?{
    guard bytes.count==43,let s=String(data:bytes,encoding:.ascii),
          s.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||[45,95].contains($0)})
    else{return nil}
    let b64=s.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")+"="
    guard let d=Data(base64Encoded:b64),d.count==32,
          d.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")==s
    else{return nil};return s
}
private func vMAC(_ token:Data,_ text:String)->String {
    HMAC<SHA256>.authenticationCode(for:Data(text.utf8),using:SymmetricKey(data:token)).map{String(format:"%02x",$0)}.joined()
}
private func vSame(_ a:String,_ b:String)->Bool {
    guard vHex(a),vHex(b) else{return false}
    var difference:UInt8=0;for (x,y) in zip(a.utf8,b.utf8){difference |= x^y};return difference==0
}
private func vNonce()throws->String {
    var bytes=[UInt8](repeating:0,count:32)
    guard SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes)==errSecSuccess else{throw NativeQAProofError.unavailable}
    return bytes.map{String(format:"%02x",$0)}.joined()
}

// Only a private, signed-pinned fixture root under this process's canonical
// temporary directory is eligible. Dedicated sandbox may deny that path;
// stop rather than use another path/bookmark/permission. Never accept
// a production runtime, renderer-supplied root or an arbitrary token file.
enum AxisNativeQAFixtureRootPolicy {case nativeTemp,signedAvailabilityOnlyPrivateTmp}
struct AxisNativeQAFixtureCredentialScope {
    let root:String
    let scope:AxisNativeQAScope
    let port:Int
    private let rootIdentity:String
    var expectedFile:URL {URL(fileURLWithPath:root+"/admin-token")}
    init(root:String,scope:AxisNativeQAScope,port:Int,policy:AxisNativeQAFixtureRootPolicy = .nativeTemp)throws{
        let leaf=URL(fileURLWithPath:root).lastPathComponent,prefix="axis-native-qa-http-fixture-"
        let suffix=String(leaf.dropFirst(prefix.count))
        guard leaf.hasPrefix(prefix),suffix.utf8.count==6,
              suffix.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)}),
              vCanonical(root)==root,
              (policy == .signedAvailabilityOnlyPrivateTmp ? root.hasPrefix("/private/tmp/axis-native-qa-http-fixture-")&&URL(fileURLWithPath:root).deletingLastPathComponent().path=="/private/tmp" : vCanonical(FileManager.default.temporaryDirectory.path)==vCanonical(URL(fileURLWithPath:root).deletingLastPathComponent().path)),
              (1024...65535).contains(port)
        else{throw NativeQAProofError.unavailable}
        let s=try vStat(root)
        guard (s.st_mode&S_IFMT)==S_IFDIR,(s.st_mode&0o777)==0o700 else{throw NativeQAProofError.unavailable}
        self.root=root;self.scope=scope;self.port=port
        // DB/WAL may be created after initial verification: directory identity
        // is device/inode/birthtime, not mutable directory timestamps.
        rootIdentity=[String(s.st_dev),String(s.st_ino),String(s.st_birthtimespec.tv_sec),String(s.st_birthtimespec.tv_nsec)].joined(separator:":")
    }
    func rootCurrent()->Bool {
        guard let s=try? vStat(root),(s.st_mode&S_IFMT)==S_IFDIR,(s.st_mode&0o777)==0o700 else{return false}
        return [String(s.st_dev),String(s.st_ino),String(s.st_birthtimespec.tv_sec),String(s.st_birthtimespec.tv_nsec)].joined(separator:":")==rootIdentity
    }
    // Exact selected ephemeral fixture file only, no bookmark or persistence.
    func readSelectedFixtureToken(_ selected:URL)throws->Data {
        guard selected.isFileURL,selected.host==nil||selected.host=="",selected.query==nil,selected.fragment==nil,
              selected.path==expectedFile.path,rootCurrent()
        else{throw NativeQAProofError.unavailable}
        let path=expectedFile.path,s=try vStat(path)
        guard (s.st_mode&S_IFMT)==S_IFREG,(s.st_mode&0o777)==0o600,s.st_nlink==1,s.st_size==44
        else{throw NativeQAProofError.unavailable}
        let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{throw NativeQAProofError.unavailable};defer{Darwin.close(fd)}
        var opened=stat(),buf=[UInt8](repeating:0,count:44),offset=0
        guard fstat(fd,&opened)==0,vIdentity(opened)==vIdentity(s) else{throw NativeQAProofError.unavailable}
        while offset<buf.count{
            let need=buf.count-offset
            let n=buf.withUnsafeMutableBytes{pread(fd,$0.baseAddress!.advanced(by:offset),need,off_t(offset))}
            guard n>0,n<=need else{throw NativeQAProofError.unavailable};offset+=n
        }
        guard fstat(fd,&opened)==0,vIdentity(opened)==vIdentity(s),try vIdentity(vStat(path))==vIdentity(s),
              rootCurrent(),buf.last==10 else{throw NativeQAProofError.unavailable}
        let key=Data(buf.dropLast());guard vToken(key) != nil,
          vSame(vMAC(key,"axis/runtime-identity/v1"),scope.strings["runtimeId"]!)
        else{throw NativeQAProofError.unavailable}
        return key
    }
}

// Future dedicated signed product only. The current Main never calls this.
// Caller explicitly initiates this native selection; no permission escalation
// or remembered credential. Source is deliberately not wired into product.
@MainActor
enum AxisNativeQAFixtureSelection {
    struct Descriptor:Equatable {
        let root:String
        let scope:AxisNativeQAScope
        let port:Int
        let policy:AxisNativeQAFixtureRootPolicy
        var expectedFile:URL{URL(fileURLWithPath:root+"/admin-token")}
    }
    static func signedDescriptor(bundle:Bundle)->Descriptor?{
        guard let c=AxisNativeQAChannelConfig.load(bundle:bundle),
              let root=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestRuntimeRoot") as? String
        else{return nil}
        if c.mode == .availabilityOnly{
            // Only lexical signed path validation before PowerBox; sandbox
            // may not grant parent metadata until exact read-only selection.
            let actualPrefix="/private/tmp/axis-native-qa-http-fixture-"
            let suffix=String(root.dropFirst(actualPrefix.count))
            guard root.hasPrefix(actualPrefix),suffix.utf8.count==6,
                  suffix.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)})
            else{return nil}
            return Descriptor(root:root,scope:c.scope,port:c.port,policy:.signedAvailabilityOnlyPrivateTmp)
        }
        // Existing launch profile retains its stricter native temp path
        // validation. No availability-only exception can authorize launch.
        guard (try? AxisNativeQAFixtureCredentialScope(root:root,scope:c.scope,port:c.port)) != nil else{return nil}
        return Descriptor(root:root,scope:c.scope,port:c.port,policy:.nativeTemp)
    }
    static func signedFixtureScope(bundle:Bundle)->AxisNativeQAFixtureCredentialScope?{
        guard let d=signedDescriptor(bundle:bundle) else{return nil}
        return try? AxisNativeQAFixtureCredentialScope(root:d.root,scope:d.scope,port:d.port,policy:d.policy)
    }
    static func selectExplicitly(bundle:Bundle,window:NSWindow,isCurrent:@escaping()->Bool,completion:@escaping(AxisNativeQAFixtureVerifier?)->Void){
        guard isCurrent(),let d=signedDescriptor(bundle:bundle),NSApp.isActive,window.isVisible else{completion(nil);return}
        let panel=NSOpenPanel();panel.canChooseDirectories=false;panel.canChooseFiles=true
        panel.allowsMultipleSelection=false;panel.resolvesAliases=false;panel.showsHiddenFiles=true
        panel.directoryURL=d.expectedFile.deletingLastPathComponent()
        panel.message="仅选择这次独立测试主机的 admin-token。只读、不保存，不接受正式主机令牌。"
        panel.prompt="仅本次授权"
        panel.beginSheetModal(for:window){response in
            guard response == .OK,isCurrent(),NSApp.isActive,window.isVisible,let url=panel.url,
                  let fresh=signedDescriptor(bundle:bundle),fresh==d,
                  url.isFileURL,url.path==d.expectedFile.path
            else{completion(nil);return}
            // Hold ONLY the read-only security scope of the exact selected
            // file for the bounded native lease; no bookmark or path fallback.
            guard url.startAccessingSecurityScopedResource() else{completion(nil);return}
            guard isCurrent(),let c=try? AxisNativeQAFixtureCredentialScope(root:d.root,scope:d.scope,port:d.port,policy:d.policy),
                  let verifier=try? AxisNativeQAFixtureVerifier(selected:url,credentialScope:c,releaseSelectedScope:{url.stopAccessingSecurityScopedResource()})
            else{url.stopAccessingSecurityScopedResource();completion(nil);return}
            guard isCurrent() else{verifier.invalidate();completion(nil);return}
            completion(verifier)
        }
    }
}

private struct QAHTTPResponse {
    let body:Data
}
// Fixed raw HTTP/1.1 client; literal AF_INET loopback, nonblocking socket,
// monotonic deadline and bounded read. Never follows redirects or connects to
// DNS/proxy/PAC; no generic URL, arbitrary headers or method exposed.
private final class QAHTTP {
    enum Route {case health,identity(String),status(body:Data,token:String,journal:String)}
    let port:Int
    let timeout:TimeInterval
    let current:()->Bool
    private let maxHeader=8192,maxBody=8192
    private var socketFD:Int32 = -1,stage=0
    init(port:Int,timeout:TimeInterval,current:@escaping()->Bool){self.port=port;self.timeout=timeout;self.current=current}
    deinit{if socketFD>=0{Darwin.close(socketFD)}}
    func request(_ route:Route)throws->QAHTTPResponse {
        let deadline=ProcessInfo.processInfo.systemUptime+timeout
        func check()throws{guard current(),ProcessInfo.processInfo.systemUptime<deadline else{throw NativeQAProofError.unavailable}}
        let method:String,path:String,extra:String,body:Data,closeAfter:Bool
        switch route{
        case .health:
            guard stage==0 else{throw NativeQAProofError.unavailable}
            method="GET";path="/api/health";extra="";body=Data();closeAfter=false
        case .identity(let nonce):
            guard stage==1,vHex(nonce) else{throw NativeQAProofError.unavailable}
            method="GET";path="/api/host/identity?challenge="+nonce;extra="";body=Data();closeAfter=false
        case .status(let payload,let token,let journal):
            guard stage==2,vToken(Data(token.utf8))==token,vHex(journal),payload.count>0,payload.count<=4096 else{throw NativeQAProofError.unavailable}
            method="POST";path="/api/host/native-model-qa/status"
            extra="Authorization: Bearer "+token+"\r\nX-Axis-Journal-Id: "+journal+"\r\nContent-Type: application/json\r\nContent-Length: "+String(payload.count)+"\r\n";body=payload;closeAfter=true
        }
        try check()
        // Use the SAME verified TCP connection for health, identity and
        // status. If it dies, refuse rather than reconnect with a bearer
        // to a potentially replaced listener. No automatic retry.
        let fresh=socketFD<0
        if fresh {
            guard stage==0 else{throw NativeQAProofError.unavailable}
            socketFD=socket(AF_INET,SOCK_STREAM,IPPROTO_TCP)
        }
        let fd=socketFD
        guard fd>=0 else{throw NativeQAProofError.unavailable}
        func wait(_ events:Int16)throws{
            while true{
                try check()
                var p=pollfd(fd:fd,events:events,revents:0)
                let n=poll(&p,1,50)
                if n<0&&errno==EINTR{continue}
                if n<0{throw NativeQAProofError.unavailable}
                if n==0{continue}
                if (p.revents & (Int16(POLLERR)|Int16(POLLNVAL))) != 0{throw NativeQAProofError.unavailable}
                if (p.revents & (events|Int16(POLLHUP))) != 0{return}
            }
        }
        if fresh {
            var noPipe:Int32=1
            guard fcntl(fd,F_SETFL,O_NONBLOCK)==0,
                  setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&noPipe,socklen_t(MemoryLayout<Int32>.size))==0 else{throw NativeQAProofError.unavailable}
            var address=sockaddr_in();address.sin_len=UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family=sa_family_t(AF_INET);address.sin_port=UInt16(port).bigEndian
            address.sin_addr=in_addr(s_addr:UInt32(0x7f000001).bigEndian)
            let connected=withUnsafePointer(to:&address){
                $0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}
            }
            if connected != 0 {
                guard errno==EINPROGRESS else{throw NativeQAProofError.unavailable};try wait(Int16(POLLOUT))
                var err:Int32=0,len=socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd,SOL_SOCKET,SO_ERROR,&err,&len)==0,err==0 else{throw NativeQAProofError.unavailable}
            }
            var peer=sockaddr_in(),peerLen=socklen_t(MemoryLayout<sockaddr_in>.size)
            let peerStatus=withUnsafeMutablePointer(to:&peer){
                $0.withMemoryRebound(to:sockaddr.self,capacity:1){getpeername(fd,$0,&peerLen)}
            }
            guard peerStatus==0,peer.sin_family==sa_family_t(AF_INET),
                  peer.sin_port==address.sin_port,peer.sin_addr.s_addr==address.sin_addr.s_addr
            else{throw NativeQAProofError.unavailable}
        }
        if !fresh {
            // Refuse an already closed peer or unsolicited bytes before
            // writing the next request. Never replace this connection.
            var probe:UInt8=0
            let n=Darwin.recv(fd,&probe,1,MSG_PEEK|MSG_DONTWAIT)
            guard n<0&&(errno==EAGAIN||errno==EWOULDBLOCK) else{throw NativeQAProofError.unavailable}
        }
        let connection=closeAfter ? "close":"keep-alive"
        var data=Data((method+" "+path+" HTTP/1.1\r\nHost: 127.0.0.1:"+String(port)+"\r\nConnection: "+connection+"\r\nAccept: application/json\r\n"+extra+"\r\n").utf8)
        data.append(body);var sent=0
        while sent<data.count{
            try check()
            let n=data.withUnsafeBytes{Darwin.send(fd,$0.baseAddress!.advanced(by:sent),data.count-sent,0)}
            if n>0{sent+=n;continue}
            if n<0&&errno==EINTR{continue}
            if n<0&&(errno==EAGAIN||errno==EWOULDBLOCK){try wait(Int16(POLLOUT));continue}
            throw NativeQAProofError.unavailable
        }
        func payloadLength(_ received:Data)throws->(Int,Int,Int)?{
            guard let end=received.range(of:Data("\r\n\r\n".utf8)) else{
                if received.count>maxHeader{throw NativeQAProofError.unavailable};return nil
            }
            guard end.lowerBound<=maxHeader,let header=String(data:received[..<end.lowerBound],encoding:.ascii) else{throw NativeQAProofError.unavailable}
            let lines=header.components(separatedBy:"\r\n")
            guard lines.first=="HTTP/1.1 200 OK",lines.count<=32 else{throw NativeQAProofError.unavailable}
            var headers:[String:String]=[:]
            for line in lines.dropFirst(){
                guard let colon=line.firstIndex(of:":"),!line.hasPrefix(" "),!line.hasPrefix("\t") else{throw NativeQAProofError.unavailable}
                let name=String(line[..<colon]).lowercased(),value=line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
                guard !name.isEmpty,name.utf8.allSatisfy({(97...122).contains($0)||(48...57).contains($0)||$0==45}),
                      headers[name]==nil,value.utf8.allSatisfy({(32...126).contains($0)}) else{throw NativeQAProofError.unavailable}
                headers[name]=value
            }
            guard headers["location"]==nil,headers["connection"]?.lowercased()==connection,
                  headers["content-type"]=="application/json; charset=utf-8" else{throw NativeQAProofError.unavailable}
            if let size=headers["content-length"]{
                guard headers["transfer-encoding"]==nil,let n=Int(size),String(n)==size,n>0,n<=maxBody else{throw NativeQAProofError.unavailable}
                return (end.upperBound,n,0)
            }
            // Node's actual reply() emits exactly one JSON chunk + zero
            // terminator. Reject extensions/trailers/multiple chunks,
            // ambiguous length/TE and any malformed/oversized chunk.
            guard headers["transfer-encoding"]=="chunked" else{throw NativeQAProofError.unavailable}
            guard let chunkEnd=received.range(of:Data("\r\n".utf8),in:end.upperBound..<received.count) else{
                if received.count-end.upperBound>8{throw NativeQAProofError.unavailable};return nil
            }
            guard let size=String(data:received[end.upperBound..<chunkEnd.lowerBound],encoding:.ascii),
                  let n=Int(size,radix:16),n>0,n<=maxBody,String(n,radix:16)==size else{throw NativeQAProofError.unavailable}
            return (chunkEnd.upperBound,n,7)
        }
        var received=Data(),buffer=[UInt8](repeating:0,count:2048),target:(Int,Int,Int)?
        while true{
            try check()
            if let (offset,length,tail)=target,received.count==offset+length+tail,!closeAfter {
                guard tail==0||received.suffix(tail)==Data("\r\n0\r\n\r\n".utf8) else{throw NativeQAProofError.unavailable}
                stage+=1;return QAHTTPResponse(body:Data(received[offset..<offset+length]))
            }
            let n=buffer.withUnsafeMutableBytes{Darwin.recv(fd,$0.baseAddress,2048,0)}
            if n==0{
                guard closeAfter,let (offset,length,tail)=target,received.count==offset+length+tail,tail==0||received.suffix(tail)==Data("\r\n0\r\n\r\n".utf8) else{throw NativeQAProofError.unavailable}
                try check();stage+=1;Darwin.close(fd);socketFD = -1
                return QAHTTPResponse(body:Data(received[offset..<offset+length]))
            }
            if n<0&&errno==EINTR{continue}
            if n<0&&(errno==EAGAIN||errno==EWOULDBLOCK){try wait(Int16(POLLIN));continue}
            guard n>0,received.count+n<=maxHeader+maxBody+16 else{throw NativeQAProofError.unavailable}
            received.append(contentsOf:buffer.prefix(n))
            if target==nil{target=try payloadLength(received)}
            if let (offset,length,tail)=target,received.count>offset+length+tail{throw NativeQAProofError.unavailable}
        }
    }
}

private func vObject(_ data:Data)throws->[String:Any]{
    guard let object=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw NativeQAProofError.unavailable}
    return object
}
private func vExact(_ object:[String:Any],_ keys:[String])->Bool{Set(object.keys)==Set(keys)}
private func vInt(_ value:Any?)->Int?{
    guard let n=value as? NSNumber,CFGetTypeID(n)==CFNumberGetTypeID(),!CFNumberIsFloatType(n) else{return nil}
    return n.intValue
}
private func vBool(_ value:Any?)->Bool?{
    guard let n=value as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else{return nil};return n.boolValue
}
private func vCanonicalEqual(_ body:Data,_ text:String)->Bool{body==Data(text.utf8)}
private func vQuote(_ safe:String)->String{"\""+safe+"\""} // only prevalidated ASCII identifiers
private func vHealth(_ body:Data)throws{
    let h=try vObject(body)
    guard vExact(h,["ok","protocol","mode","host","capabilities"]),vBool(h["ok"])==true,vInt(h["protocol"])==1,
          h["mode"] as? String=="local-demo-marker",h["host"] as? String=="127.0.0.1",
          let caps=h["capabilities"] as? [String],caps.count<=32,Set(caps).count==caps.count,
          caps.allSatisfy({!$0.isEmpty&&$0.utf8.count<=64&&$0.utf8.allSatisfy{(97...122).contains($0)||(48...57).contains($0)||$0==45}}),
          ["host-proof-v1","journal-proof-v1","native-model-qa-v1"].allSatisfy(caps.contains)
    else{throw NativeQAProofError.unavailable}
    let expected="{\"ok\":true,\"protocol\":1,\"mode\":\"local-demo-marker\",\"host\":\"127.0.0.1\",\"capabilities\":["+caps.map(vQuote).joined(separator:",")+"]}"
    guard vCanonicalEqual(body,expected) else{throw NativeQAProofError.unavailable}
}
private func vProve(_ body:Data,scope:AxisNativeQAScope,port:Int,nonce:String,key:Data)throws{
    let d=try vObject(body),s=scope.strings
    guard vExact(d,["runtimeId","instanceId","port","nonce","proof","journalId","journalProof"]),
          let runtime=d["runtimeId"] as? String,runtime==s["runtimeId"],
          let instance=d["instanceId"] as? String,instance==s["instanceId"],
          let journal=d["journalId"] as? String,journal==s["journalId"],vInt(d["port"])==port,d["nonce"] as? String==nonce,
          let proof=d["proof"] as? String,let journalProof=d["journalProof"] as? String,
          vSame(vMAC(key,"axis/runtime-identity/v1"),runtime),
          vSame(vMAC(key,["axis/host-proof/v1",runtime,instance,String(port),nonce].joined(separator:"\n")),proof),
          vSame(vMAC(key,["axis/journal-proof/v1",runtime,instance,String(port),nonce,journal].joined(separator:"\n")),journalProof)
    else{throw NativeQAProofError.unavailable}
    let expected="{\"runtimeId\":"+vQuote(runtime)+",\"instanceId\":"+vQuote(instance)+",\"port\":"+String(port)+",\"nonce\":"+vQuote(nonce)+",\"proof\":"+vQuote(proof)+",\"journalId\":"+vQuote(journal)+",\"journalProof\":"+vQuote(journalProof)+"}"
    guard vCanonicalEqual(body,expected) else{throw NativeQAProofError.unavailable}
}
private func vStatusBody(scope:AxisNativeQAScope,port:Int,key:Data)throws->Data {
    let s=scope.strings,nonce=try vNonce(),now=Int64(Date().timeIntervalSince1970*1000)
    let fields=["actorId","projectId","sessionId","requestId","approvalId","manifestDigest"]
    let params=Dictionary(uniqueKeysWithValues:fields.map{($0,s[$0]!)})
    let macArray:[Any]=["axis/native-model-qa-control/v1",s["runtimeId"]!,s["instanceId"]!,port,s["journalId"]!,nonce,now,"status",fields.map{s[$0]!},false]
    let encoded=try JSONSerialization.data(withJSONObject:macArray,options:[.withoutEscapingSlashes])
    guard let text=String(data:encoded,encoding:.utf8) else{throw NativeQAProofError.unavailable}
    let p:[String:Any]=["runtimeId":s["runtimeId"]!,"instanceId":s["instanceId"]!,"port":port,"journalId":s["journalId"]!,
                        "nonce":nonce,"issuedAt":now,"action":"status","params":params,"proof":vMAC(key,text)]
    // JSON.stringify canonical check accepts the exact sorted field order
    // carried on the wire; HMAC array field order is separately fixed.
    return try JSONSerialization.data(withJSONObject:p,options:[.sortedKeys,.withoutEscapingSlashes])
}
private func vStatus(_ body:Data,scope:AxisNativeQAScope,port:Int,phase:AxisNativeQAProofPhase)throws{
    let d=try vObject(body),s=scope.strings
    guard vExact(d,["version","scope","receipt"]),vInt(d["version"])==1,
          let peer=d["scope"] as? [String:Any],vExact(peer,["runtimeId","instanceId","port","journalId"]),
          peer["runtimeId"] as? String==s["runtimeId"],peer["instanceId"] as? String==s["instanceId"],
          peer["journalId"] as? String==s["journalId"],vInt(peer["port"])==port,
          let r=d["receipt"] as? [String:Any],vExact(r,["source","technical","quality","reason","generated","eog","utf8","answerClass","published"]),
          r["source"] as? String=="disposable_native_qa_controller",let state=r["technical"] as? String,
          ["not_recorded","prepared","dispatch_committed"].contains(state),
          phase != .launch || state=="dispatch_committed",
          r["quality"] as? String=="not_evaluated",vBool(r["published"])==false,
          ["generated","eog","utf8","answerClass"].allSatisfy({r[$0] is NSNull})
    else{throw NativeQAProofError.unavailable}
    let reason:String
    switch state{
    case "not_recorded":guard r["reason"] is NSNull else{throw NativeQAProofError.unavailable};reason="null"
    case "prepared":guard r["reason"] as? String=="approved_fixture" else{throw NativeQAProofError.unavailable};reason=vQuote("approved_fixture")
    case "dispatch_committed":guard r["reason"] as? String=="claimed" else{throw NativeQAProofError.unavailable};reason=vQuote("claimed")
    default:throw NativeQAProofError.unavailable
    }
    let prefix="{\"version\":1,\"scope\":{\"runtimeId\":"+vQuote(s["runtimeId"]!)+",\"instanceId\":"+vQuote(s["instanceId"]!)+",\"port\":"+String(port)+",\"journalId\":"+vQuote(s["journalId"]!)+"},\"receipt\":"
    let receipt="{\"source\":\"disposable_native_qa_controller\",\"technical\":"+vQuote(state)+",\"quality\":\"not_evaluated\",\"reason\":"+reason+",\"generated\":null,\"eog\":null,\"utf8\":null,\"answerClass\":null,\"published\":false}}"
    guard vCanonicalEqual(body,prefix+receipt) else{throw NativeQAProofError.unavailable}
}

final class AxisNativeQAFixtureVerifier {
    private let fixture:AxisNativeQAFixtureCredentialScope
    private var key:Data?
    private var releaseSelectedScope:(()->Void)?
    private let lock=NSLock()
    private var generation=0,busy=false
    private let timeout:TimeInterval
    #if AXIS_NATIVE_QA_CHANNEL_TEST
    private(set) var lastTestStage="not_started"
    #endif
    init(selected:URL,credentialScope:AxisNativeQAFixtureCredentialScope,timeout:TimeInterval=3,releaseSelectedScope:(()->Void)?=nil)throws{
        guard timeout>=0.1,timeout<=3 else{throw NativeQAProofError.unavailable}
        self.fixture=credentialScope;self.timeout=timeout
        self.key=try credentialScope.readSelectedFixtureToken(selected)
        self.releaseSelectedScope=releaseSelectedScope
    }
    func invalidate(){lock.lock();generation+=1;key=nil;let release=releaseSelectedScope;releaseSelectedScope=nil;lock.unlock();release?()}
    deinit{releaseSelectedScope?()}
    // Trusted native caller only. Fresh proof runs off the UI thread;
    // invalidation before callback suppresses a formerly valid result.
    func verifyAsync(scope:AxisNativeQAScope,port:Int,phase:AxisNativeQAProofPhase,completion:@escaping(Bool)->Void){
        lock.lock();let epoch=generation;lock.unlock()
        DispatchQueue.global(qos:.utility).async {
            let ok=self.verify(scope:scope,port:port,phase:phase)
            DispatchQueue.main.async {
                self.lock.lock();let stillCurrent=self.generation==epoch&&self.key != nil;self.lock.unlock()
                completion(ok&&stillCurrent&&self.fixture.rootCurrent())
            }
        }
    }
    // Synchronous bounded proof; future native caller runs on private
    // background queue. No main thread I/O or mutable Flutter authority.
    func verify(scope:AxisNativeQAScope,port:Int,phase:AxisNativeQAProofPhase)->Bool{
        lock.lock()
        guard !busy,scope==fixture.scope,port==fixture.port,let k=key else{lock.unlock();return false}
        busy=true;let epoch=generation;lock.unlock()
        defer{lock.lock();busy=false;lock.unlock()}
        func current()->Bool{
            lock.lock();let live=generation==epoch&&key != nil;lock.unlock()
            return live&&fixture.rootCurrent()
        }
        var stage="health_transport"
        defer{
            _=stage
            #if AXIS_NATIVE_QA_CHANNEL_TEST
            lastTestStage=stage
            #endif
        }
        do{
            let http=QAHTTP(port:port,timeout:timeout,current:current)
            let health=try http.request(.health).body;stage="health_body";try vHealth(health)
            stage="identity_transport";let nonce=try vNonce()
            let proof=try http.request(.identity(nonce)).body;stage="identity_body";try vProve(proof,scope:scope,port:port,nonce:nonce,key:k)
            stage="current_scope";guard current(),let token=vToken(k) else{return false}
            stage="status_transport";let body=try vStatusBody(scope:scope,port:port,key:k)
            let status=try http.request(.status(body:body,token:token,journal:scope.strings["journalId"]!)).body
            stage="status_body";try vStatus(status,scope:scope,port:port,phase:phase)
            stage="complete";return current()
        }catch{return false}
    }
}
