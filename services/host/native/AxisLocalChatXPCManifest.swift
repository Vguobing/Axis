// An authenticated detached *fixture* manifest. Its public key is compiled
// into the two independently signed binaries, never obtained at runtime.
// No production factory, account, Keychain or network access.
import Foundation
import CryptoKit

@_cdecl("axis_fixture_manifest_verify")
func axisFixtureManifestVerify(_ payload:UnsafePointer<UInt8>?,_ bytes:Int,
    _ signature:UnsafePointer<UInt8>?,_ key:UnsafePointer<UInt8>?,
    _ digest:UnsafeMutablePointer<CChar>?) -> Int32 {
    guard let payload,let signature,let key,let digest,(1...1024).contains(bytes) else{return 0}
    let content=Data(bytes:payload,count:bytes),publicKey=Data(bytes:key,count:32)
    // A zero key is the mandatory default-off build; reject even before
    // attempting CryptoKit parsing. Actual release authority is not present.
    guard publicKey.contains(where:{$0 != 0}),
          let verifier=try? Curve25519.Signing.PublicKey(rawRepresentation:publicKey),
          verifier.isValidSignature(Data(bytes:signature,count:64),for:content) else{return 0}
    let hash=SHA256.hash(data:content).map{String(format:"%02x",$0)}.joined()
    for (i,b) in hash.utf8.enumerated(){digest[i]=CChar(bitPattern:b)}
    digest[64]=0;return 1
}
