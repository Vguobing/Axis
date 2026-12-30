import Foundation
import CryptoKit
@main struct Test {
 static func main() throws {
  let info=AxisBuildInfo.record(["CFBundleShortVersionString":"0.0.1","CFBundleVersion":"1"],platform:"macos")
  precondition(info["version"] as? String=="0.0.1" && info["build"] as? String=="1" && info["revision"]==nil)
  precondition(AxisBuildInfo.record(["CFBundleShortVersionString":"unknown","CFBundleVersion":"01"],platform:"ios")["version"]==nil)
  let key=Curve25519.Signing.PrivateKey(),now:Int64=1800000000000
  let trust=AxisUpdateTrust(key:key.publicKey,signer:"fixture-publisher",origin:"updates.example.invalid",platform:"macos",architecture:"arm64",channel:"stable")
  let value:[String:Any]=["version":1,"sequence":2,"displayVersion":"v0.0.0002","platform":"macos","architecture":"arm64","channel":"stable","buildName":"0.0.2","buildNumber":2,"sourceRevision":String(repeating:"a",count:40),"artifactId":"Axis-2.zip","url":"https://updates.example.invalid/releases/Axis-2.zip","size":12345,"sha256":String(repeating:"b",count:64),"issuedAt":now-1000,"expiresAt":now+1000,"signerIdentity":"fixture-publisher","minOS":"14.0","notesZh":"改善设备连接\n修复错误","notesEn":"Improve device connection\nFix errors"]
  func encoded(_ v:[String:Any])throws->Data{try JSONSerialization.data(withJSONObject:v,options:[.sortedKeys,.withoutEscapingSlashes])}
  let bytes=try encoded(value),sig=try key.signature(for:bytes)
  let verified=try AxisUpdateManifest.verify(bytes,signature:sig,trust:trust,now:now,installedSequence:1,installedBuild:1)
  precondition(verified.hasUpdate(installedSequence:1,installedBuild:1));precondition(!verified.hasUpdate(installedSequence:2,installedBuild:2))
  precondition(AxisUpdateManifest.check(bytes,signature:sig,trust:trust,now:now,installedSequence:1,installedBuild:1,currentOS:"14.1")["state"] as? String=="newer")
  precondition(AxisUpdateManifest.check(bytes,signature:sig,trust:trust,now:now,installedSequence:2,installedBuild:2,currentOS:"14.0",installedRevision:String(repeating:"a",count:40))["state"] as? String=="current")
  precondition(AxisUpdateManifest.check(bytes,signature:sig,trust:trust,now:now,installedSequence:2,installedBuild:2,currentOS:"14.0")["state"] as? String=="unknown")
  precondition(AxisUpdateManifest.check(bytes,signature:sig,trust:trust,now:now,installedSequence:2,installedBuild:2,currentOS:"14.0",installedRevision:String(repeating:"c",count:40))["state"] as? String=="unknown")
  precondition(AxisUpdateManifest.check(bytes,signature:sig,trust:trust,now:now,installedSequence:1,installedBuild:1,currentOS:"13.9")["state"] as? String=="unsupported")
  precondition(AxisUpdateManifest.check(bytes,signature:Data(repeating:0,count:64),trust:trust,now:now,installedSequence:1,installedBuild:1,currentOS:"14.0")["state"] as? String=="unknown")
  func fails(_ data:Data,_ signature:Data,_ sequence:Int64=1){ do{_ = try AxisUpdateManifest.verify(data,signature:signature,trust:trust,now:now,installedSequence:sequence,installedBuild:1);fatalError("accepted invalid manifest")}catch{} }
  fails(bytes,Data(repeating:0,count:64));fails(bytes,sig,3)
  for(k,v) in [("platform","ios" as Any),("channel","preview"),("architecture","x64"),("url","http://updates.example.invalid/releases/Axis-2.zip"),("url","https://evil.example.invalid/releases/Axis-2.zip"),("sha256","invalid"),("size",true),("expiresAt",now),("signerIdentity","wrong"),("sequence",1.0),("buildNumber",3),("notesZh","bad\u{061C}"),("notesEn","bad\u{FEFF}"),("minOS","14.invalid"),("notesZh",""),("notesEn",String(repeating:"x",count:4001)),("notesEn","bad\u{202E}text")] {var changed=value;changed[k]=v;let payload=try encoded(changed);fails(payload,try key.signature(for:payload))}
  print("PASS native build metadata and signed manifest")
 }
}
