// Disconnected SIWC ID-token signature/claims verifier. No network, OAuth
// callback, Keychain, credential store, account grant or production channel.
// Official references verified 2026-12-31:
// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
// https://auth.openai.com/.well-known/openid-configuration
// https://developers.openai.com/siwc/website
// Only the future native HTTPS loader may authorize the official JWKS.
// Synthetic keys never establish account identity or plan-use authorization.
import Foundation
import Security

enum AxisOpenAIPlanIDTokenError: Error, Equatable {
    case trustUnavailable, invalidExpectation, malformedToken, malformedJSON
    case unsupportedHeader, invalidSigningKeys, unknownSigningKey
    case invalidSignature, invalidClaims, expired, identityMismatch
}

enum AxisOpenAIPlanStrictJSON {
    case object([String: AxisOpenAIPlanStrictJSON])
    case array([AxisOpenAIPlanStrictJSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    var object: [String: AxisOpenAIPlanStrictJSON]? {
        if case .object(let x) = self { return x }; return nil
    }
    var array: [AxisOpenAIPlanStrictJSON]? {
        if case .array(let x) = self { return x }; return nil
    }
    var string: String? {
        if case .string(let x) = self { return x }; return nil
    }
    var integer: Int64? {
        guard case .number(let text) = self, let value = Int64(text), String(value) == text else { return nil }
        return value
    }
}

/// Bounded strict JSON parser preserving number lexemes and rejecting
/// duplicate keys at every depth (including escaped aliases). Foundation
/// is used only to decode a lexically validated individual string, never
/// to parse an object whose duplicate keys could be silently discarded.
struct AxisOpenAIPlanStrictJSONReader {
    let bytes: [UInt8]
    var offset = 0
    var nodes = 0
    static let maxDepth = 16
    static let maxNodes = 4096
    static let maxItems = 256
    static let maxStringBytes = 16_384

    init(_ data: Data, maximum: Int) throws {
        guard !data.isEmpty, data.count <= maximum,
              String(data: data, encoding: .utf8) != nil else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        bytes = Array(data)
    }
    private var current: UInt8? { offset < bytes.count ? bytes[offset] : nil }
    private mutating func space() {
        while let b = current, [9,10,13,32].contains(b) { offset += 1 }
    }
    private mutating func take(_ expected: UInt8) throws {
        guard current == expected else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        offset += 1
    }
    private mutating func literal(_ value: String) throws {
        for b in value.utf8 { try take(b) }
    }
    private func decimal(_ b: UInt8?) -> Bool {
        guard let b = b else { return false }; return (48...57).contains(b)
    }
    private mutating func digits() throws {
        guard decimal(current) else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        while decimal(current) { offset += 1 }
    }
    private mutating func number() throws -> AxisOpenAIPlanStrictJSON {
        let start = offset
        if current == 45 { offset += 1 }
        if current == 48 { offset += 1; guard !decimal(current) else { throw AxisOpenAIPlanIDTokenError.malformedJSON } }
        else { try digits() }
        if current == 46 { offset += 1; try digits() }
        if current == 101 || current == 69 {
            offset += 1
            if current == 43 || current == 45 { offset += 1 }
            try digits()
        }
        guard offset - start <= 64 else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        return .number(String(decoding: bytes[start..<offset], as: UTF8.self))
    }
    private mutating func codeUnit() throws -> UInt16 {
        var value: UInt16 = 0
        for _ in 0..<4 {
            guard let b = current else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
            let n: UInt8
            switch b {
            case 48...57: n=b-48
            case 65...70: n=b-55
            case 97...102: n=b-87
            default: throw AxisOpenAIPlanIDTokenError.malformedJSON
            }
            value = (value << 4) | UInt16(n)
            offset += 1
        }
        return value
    }
    private mutating func readString() throws -> String {
        let start = offset
        try take(34)
        while let b = current {
            guard offset - start <= Self.maxStringBytes + 1 else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
            offset += 1
            if b == 34 {
                let raw = Data(bytes[start..<offset])
                guard let decoded = (try? JSONSerialization.jsonObject(with:raw, options:[.fragmentsAllowed])) as? String,
                      decoded.utf8.count <= Self.maxStringBytes else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                return decoded
            }
            guard b >= 32 else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
            if b == 92 {
                guard let escape = current else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                offset += 1
                if escape == 117 {
                    let value = try codeUnit()
                    if (0xD800...0xDBFF).contains(value) {
                        try take(92); try take(117)
                        guard (0xDC00...0xDFFF).contains(try codeUnit()) else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                    } else {
                        guard !(0xDC00...0xDFFF).contains(value) else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                    }
                } else {
                    guard [34,47,92,98,102,110,114,116].contains(escape) else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                }
            }
        }
        throw AxisOpenAIPlanIDTokenError.malformedJSON
    }
    private mutating func value(depth: Int) throws -> AxisOpenAIPlanStrictJSON {
        nodes += 1
        guard nodes <= Self.maxNodes, depth <= Self.maxDepth else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        space()
        guard let first = current else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        switch first {
        case 123:
            offset += 1; space()
            var result: [String:AxisOpenAIPlanStrictJSON] = [:]
            if current == 125 { offset += 1; return .object(result) }
            while true {
                space()
                let key = try readString()
                guard result[key] == nil, result.count < Self.maxItems else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                space(); try take(58)
                result[key] = try value(depth:depth+1)
                space()
                if current == 125 { offset += 1; return .object(result) }
                try take(44)
            }
        case 91:
            offset += 1; space()
            var result: [AxisOpenAIPlanStrictJSON] = []
            if current == 93 { offset += 1; return .array(result) }
            while true {
                guard result.count < Self.maxItems else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
                result.append(try value(depth:depth+1))
                space()
                if current == 93 { offset += 1; return .array(result) }
                try take(44)
            }
        case 34: return .string(try readString())
        case 116: try literal("true"); return .bool(true)
        case 102: try literal("false"); return .bool(false)
        case 110: try literal("null"); return .null
        case 45,48...57: return try number()
        default: throw AxisOpenAIPlanIDTokenError.malformedJSON
        }
    }
    mutating func object() throws -> [String:AxisOpenAIPlanStrictJSON] {
        let result = try value(depth:0)
        space()
        guard offset == bytes.count, let object = result.object else { throw AxisOpenAIPlanIDTokenError.malformedJSON }
        return object
    }
}

private func base64URL(_ raw: Data) -> String {
    raw.base64EncodedString().replacingOccurrences(of:"+",with:"-")
        .replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
}
private func decodeBase64URL(_ value: String, maximum: Int) throws -> Data {
    guard !value.isEmpty, value.utf8.count <= maximum, value.utf8.count % 4 != 1,
          value.utf8.allSatisfy({ (65...90).contains($0)||(97...122).contains($0)||(48...57).contains($0)||$0==45||$0==95 })
    else { throw AxisOpenAIPlanIDTokenError.malformedToken }
    var base = value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
    base += String(repeating:"=",count:(4-base.utf8.count%4)%4)
    guard let decoded = Data(base64Encoded:base), base64URL(decoded) == value else {
        throw AxisOpenAIPlanIDTokenError.malformedToken
    }
    return decoded
}
private func visibleASCII(_ value: String, max: Int) -> Bool {
    !value.isEmpty && value.utf8.count <= max && value.utf8.allSatisfy { (33...126).contains($0) }
}
private func constantTimeSame(_ lhs: String,_ rhs: String) -> Bool {
    let a=Array(lhs.utf8),b=Array(rhs.utf8)
    guard a.count == b.count else { return false }
    var diff:UInt8=0
    for i in a.indices { diff |= a[i]^b[i] }
    return diff==0
}

/// Native pending-attempt expectation. The future controller captures wall
/// clock seconds when creating its separately monotonic/one-use OAuth lease,
/// and supplies the issued client ID, original nonce and returning subject.
/// These values alone establish neither identity nor account authorization.
struct AxisOpenAIPlanIDTokenExpectation {
    let issuedClientID: String
    let nonce: String
    let previousSubject: String?
    let attemptStartedAt: Int64
    let attemptExpiresAt: Int64

    init(issuedClientID: String, nonce: String, previousSubject: String? = nil,
         attemptStartedAt: Int64, attemptExpiresAt: Int64) throws {
        let contract = AxisOpenAIPlanSignInContract.self
        guard contract.validIssuedClientID(issuedClientID),
              nonce.utf8.count == 43,
              (try? decodeBase64URL(nonce,maximum:43))?.count == 32,
              previousSubject.map({ contract.validSubject($0) }) ?? true,
              attemptStartedAt > 5,
              attemptExpiresAt > attemptStartedAt,
              attemptExpiresAt <= 253_402_300_799,
              attemptExpiresAt - attemptStartedAt <= Int64(contract.attemptLifetimeMs/1_000)
        else { throw AxisOpenAIPlanIDTokenError.invalidExpectation }
        self.issuedClientID=issuedClientID
        self.nonce=nonce
        self.previousSubject=previousSubject
        self.attemptStartedAt=attemptStartedAt
        self.attemptExpiresAt=attemptExpiresAt
    }
}

/// Minimal opaque, native-only result. It does not identify a workspace,
/// assert email verification, grant plan use, persist credentials or expose
/// any raw token/claim object. No production constructor is exported.
struct AxisOpenAIPlanVerifiedIDTokenIdentity: Equatable {
    let issuer: String
    let issuedClientID: String
    let subject: String
    let issuedAt: Int64
    let expiresAt: Int64
    let sessionID: String?
    fileprivate init(issuer: String, issuedClientID: String, subject: String,
                     issuedAt: Int64, expiresAt: Int64, sessionID: String?) {
        self.issuer=issuer
        self.issuedClientID=issuedClientID
        self.subject=subject
        self.issuedAt=issuedAt
        self.expiresAt=expiresAt
        self.sessionID=sessionID
    }
}

enum AxisOpenAIPlanIDTokenVerifier {
    // Verified provider discovery, not configurable by token/client callers.
    static let issuer = "https://auth.openai.com"
    static let discoveryEndpoint = "https://auth.openai.com/.well-known/openid-configuration"
    static let jwksEndpoint = "https://auth.openai.com/.well-known/jwks.json"
    static let signingAlgorithm = "RS256"
    static let maxTokenBytes = 65_536
    static let maxJWKSBytes = 1_048_576
    private static let maximumJWTNumericDate: Int64 = 253_402_300_799
    // Local policy: 5s issuer clock tolerance for iat/nbf, but never accept
    // an already expired token. Attempt lifetime is separately fenced.
    private static let clockSkewSeconds: Int64 = 5

    /// Deliberately closed until a native HTTPS loader verifies the official
    /// discovery and JWKS from these exact hosts/URLs with normal OS trust,
    /// bounded response, freshness, no redirects/credential forwarding,
    /// and no token-controlled key source. No caller-supplied trusted key API.
    static func verifyProduction(_ rawToken: String, expectation: AxisOpenAIPlanIDTokenExpectation,
                                 nowUnixSeconds: Int64) throws -> AxisOpenAIPlanVerifiedIDTokenIdentity {
        _ = rawToken; _ = expectation; _ = nowUnixSeconds
        throw AxisOpenAIPlanIDTokenError.trustUnavailable
    }

    #if AXIS_OPENAI_PLAN_ID_TOKEN_TEST
    struct SyntheticVerification {
        let claims: AxisOpenAIPlanVerifiedIDTokenIdentity
        var evidence: String { "synthetic_signature_validated_not_identity_authorized" }
    }
    /// Test-only entry accepts ephemeral synthetic JWKS bytes. This method
    /// and its fixture evidence are not compiled into production.
    static func verifySynthetic(_ rawToken: String, syntheticJWKS: Data,
                                expectation: AxisOpenAIPlanIDTokenExpectation,
                                nowUnixSeconds: Int64) throws -> SyntheticVerification {
        SyntheticVerification(claims:try verifyCore(rawToken,jwks:syntheticJWKS,
            expectation:expectation,now:nowUnixSeconds))
    }
    #endif

    private static func verifyCore(_ token: String,jwks: Data,
                                   expectation: AxisOpenAIPlanIDTokenExpectation,
                                   now: Int64) throws -> AxisOpenAIPlanVerifiedIDTokenIdentity {
        guard now >= expectation.attemptStartedAt, now < expectation.attemptExpiresAt else {
            throw AxisOpenAIPlanIDTokenError.expired
        }
        guard !token.isEmpty, token.utf8.count <= maxTokenBytes else { throw AxisOpenAIPlanIDTokenError.malformedToken }
        let pieces = token.split(separator:".",omittingEmptySubsequences:false).map(String.init)
        guard pieces.count == 3 else { throw AxisOpenAIPlanIDTokenError.malformedToken }
        let headerData = try decodeBase64URL(pieces[0],maximum:4096)
        let claimData = try decodeBase64URL(pieces[1],maximum:maxTokenBytes)
        let signature = try decodeBase64URL(pieces[2],maximum:1024)
        var headerReader = try AxisOpenAIPlanStrictJSONReader(headerData,maximum:4096)
        let header = try headerReader.object()
        // Nothing other than these fields is supported. In particular jku,
        // jwk, x5u, x5c, crit, b64 and nested/alternate token types cannot
        // influence the key source or signature path.
        guard Set(header.keys).isSubset(of:Set(["alg","kid","typ"])),
              header["alg"]?.string == signingAlgorithm,
              let kid=header["kid"]?.string, visibleASCII(kid,max:256),
              header["typ"] == nil || header["typ"]?.string == "JWT"
        else { throw AxisOpenAIPlanIDTokenError.unsupportedHeader }

        let key = try selectPublicKey(jwks,kid:kid)
        let signingBytes = Data((pieces[0]+"."+pieces[1]).utf8)
        guard signature.count == SecKeyGetBlockSize(key),
              SecKeyIsAlgorithmSupported(key,.verify,.rsaSignatureMessagePKCS1v15SHA256),
              SecKeyVerifySignature(key,.rsaSignatureMessagePKCS1v15SHA256,
                                    signingBytes as CFData,signature as CFData,nil)
        else { throw AxisOpenAIPlanIDTokenError.invalidSignature }

        // Claims are examined only after the actual signature succeeds.
        var claimReader = try AxisOpenAIPlanStrictJSONReader(claimData,maximum:maxTokenBytes)
        let claims = try claimReader.object()
        return try validateClaims(claims,expected:expectation,now:now)
    }

    private static func selectPublicKey(_ data: Data,kid: String) throws -> SecKey {
        let document: [String:AxisOpenAIPlanStrictJSON]
        do {
            var reader = try AxisOpenAIPlanStrictJSONReader(data,maximum:maxJWKSBytes)
            document = try reader.object()
        } catch { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        guard Set(document.keys) == Set(["keys"]), let keys=document["keys"]?.array,
              !keys.isEmpty, keys.count <= 128 else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        var seen = Set<String>()
        var selected: [String:AxisOpenAIPlanStrictJSON]?
        for entry in keys {
            guard let object=entry.object else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
            if let value=object["kid"] {
                guard let name=value.string,visibleASCII(name,max:256),seen.insert(name).inserted
                else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
                if name == kid { selected=object }
            }
        }
        guard let key=selected else { throw AxisOpenAIPlanIDTokenError.unknownSigningKey }
        return try validatedRSAPublicKey(key)
    }

    // Structural/cryptographic parse only; no trust or account grant.
    static func validateOfficialJWKSStructure(_ data: Data) throws -> Int {
        var reader=try AxisOpenAIPlanStrictJSONReader(data,maximum:maxJWKSBytes)
        let document=try reader.object()
        guard Set(document.keys)==Set(["keys"]),let entries=document["keys"]?.array,
              !entries.isEmpty,entries.count<=128 else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        var kids=Set<String>()
        for entry in entries {
            guard let key=entry.object,let kid=key["kid"]?.string,
                  visibleASCII(kid,max:256),kids.insert(kid).inserted
            else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
            _ = try validatedRSAPublicKey(key)
        }
        return entries.count
    }

    private static func validatedRSAPublicKey(_ key:[String:AxisOpenAIPlanStrictJSON]) throws -> SecKey {
        guard key["kty"]?.string=="RSA",
              key["alg"]==nil || key["alg"]?.string==signingAlgorithm,
              key["use"]==nil || key["use"]?.string=="sig",
              Set(key.keys).isDisjoint(with:Set(["d","p","q","dp","dq","qi","oth","k","jku","jwk","x5u"])),
              let n=key["n"]?.string,let e=key["e"]?.string
        else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        if let ops=key["key_ops"] {
            // Selected RSA public signing key should permit verify only.
            guard let values=ops.array,values.count==1,values[0].string=="verify" else {
                throw AxisOpenAIPlanIDTokenError.invalidSigningKeys
            }
        }
        return try makeRSAPublicKey(modulus:n,exponent:e)
    }

    private static func makeRSAPublicKey(modulus: String,exponent: String) throws -> SecKey {
        let n:Data,e:Data
        do {
            n=try decodeBase64URL(modulus,maximum:1024)
            e=try decodeBase64URL(exponent,maximum:16)
        } catch { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        guard let first=n.first,first != 0,let last=n.last,last&1==1,
              let exponentFirst=e.first,exponentFirst != 0,e.count<=4 else {
            throw AxisOpenAIPlanIDTokenError.invalidSigningKeys
        }
        let bitLength=n.count*8-first.leadingZeroBitCount
        var smallExponent:UInt64=0
        for byte in e { smallExponent=(smallExponent<<8)|UInt64(byte) }
        guard (2048...4096).contains(bitLength),smallExponent>=3,
              smallExponent<=2_147_483_647,smallExponent&1==1 else {
            throw AxisOpenAIPlanIDTokenError.invalidSigningKeys
        }
        // PKCS#1 RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }
        // JWK Base64urlUInt has no leading zero; DER INTEGER is signed,
        // so a positive canonical leading-zero byte is added if necessary.
        func length(_ count:Int)->Data {
            if count < 128 { return Data([UInt8(count)]) }
            var value=count,bytes:[UInt8]=[]
            while value>0 { bytes.insert(UInt8(value&255),at:0);value>>=8 }
            return Data([0x80|UInt8(bytes.count)]+bytes)
        }
        func integerDER(_ bytes:Data)->Data {
            var positive=bytes
            if let first=positive.first,first&0x80 != 0 { positive.insert(0,at:0) }
            return Data([2])+length(positive.count)+positive
        }
        let payload=integerDER(n)+integerDER(e)
        let der=Data([0x30])+length(payload.count)+payload
        let attrs:[CFString:Any]=[
            kSecAttrKeyType:kSecAttrKeyTypeRSA,
            kSecAttrKeyClass:kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits:bitLength,
        ]
        guard let key=SecKeyCreateWithData(der as CFData,attrs as CFDictionary,nil),
              SecKeyGetBlockSize(key)==n.count else { throw AxisOpenAIPlanIDTokenError.invalidSigningKeys }
        return key
    }

    private static func validateClaims(_ claims:[String:AxisOpenAIPlanStrictJSON],
                                       expected:AxisOpenAIPlanIDTokenExpectation,
                                       now:Int64) throws -> AxisOpenAIPlanVerifiedIDTokenIdentity {
        guard claims["iss"]?.string==issuer,
              let subject=claims["sub"]?.string,AxisOpenAIPlanSignInContract.validSubject(subject),
              let nonce=claims["nonce"]?.string,visibleASCII(nonce,max:128),
              constantTimeSame(nonce,expected.nonce),
              let iat=claims["iat"]?.integer,let exp=claims["exp"]?.integer,
              iat>0,exp>iat,exp<=maximumJWTNumericDate,iat<=maximumJWTNumericDate,
              iat>=expected.attemptStartedAt-clockSkewSeconds,
              iat<=now+clockSkewSeconds
        else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
        guard exp>now else { throw AxisOpenAIPlanIDTokenError.expired }

        let audiences:[String]
        if let single=claims["aud"]?.string { audiences=[single] }
        else if let array=claims["aud"]?.array,!array.isEmpty,array.count<=8 {
            var values:[String]=[]
            for value in array {
                guard let text=value.string else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
                values.append(text)
            }
            audiences=values
        } else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
        guard audiences.allSatisfy({visibleASCII($0,max:256)}),
              Set(audiences).count==audiences.count,
              audiences.contains(expected.issuedClientID)
        else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
        if audiences.count>1 || claims["azp"] != nil {
            guard claims["azp"]?.string==expected.issuedClientID else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
        }
        if let value=claims["nbf"] {
            guard let nbf=value.integer,nbf>0,nbf<exp,nbf<=now+clockSkewSeconds else {
                throw AxisOpenAIPlanIDTokenError.invalidClaims
            }
        }
        let sid:String?
        if let value=claims["sid"] {
            guard let text=value.string,visibleASCII(text,max:512) else { throw AxisOpenAIPlanIDTokenError.invalidClaims }
            sid=text
        } else { sid=nil }
        if let previous=expected.previousSubject, !constantTimeSame(previous,subject) {
            throw AxisOpenAIPlanIDTokenError.identityMismatch
        }
        return AxisOpenAIPlanVerifiedIDTokenIdentity(issuer:issuer,issuedClientID:expected.issuedClientID,
            subject:subject,issuedAt:iat,expiresAt:exp,sessionID:sid)
    }
}
