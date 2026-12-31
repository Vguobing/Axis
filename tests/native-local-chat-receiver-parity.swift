// Pure test crypto verifier only, never linked with the actual helper.
import Foundation
import CryptoKit
@_cdecl("fixture_ed25519_verify")
public func fixtureVerify(_ bytes: UnsafePointer<UInt8>, _ length: Int,
                          _ signature: UnsafePointer<UInt8>, _ key: UnsafePointer<UInt8>) -> Bool {
    guard length > 0 && length <= 3072,
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: Data(bytes: key, count: 32)) else { return false }
    return publicKey.isValidSignature(Data(bytes: signature, count: 64), for: Data(bytes: bytes, count: length))
}
