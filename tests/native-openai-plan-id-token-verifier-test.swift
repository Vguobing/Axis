// Entirely synthetic, in-memory RSA keys and JWTs. No account, network,
// Keychain persistence/lookup, token endpoint, JWKS request or real identity.
import Foundation
import Security

private enum TestFailure: Error { case failed }
private var checks = 0
private func require(_ ok:Bool,_ stage:String) throws {
    checks+=1
    if !ok { print("FAIL "+stage);throw TestFailure.failed }
}
private func expect(_ error:AxisOpenAIPlanIDTokenError,_ stage:String,_ body:()throws->Void) throws {
    do { try body();try require(false,stage) }
    catch let actual as AxisOpenAIPlanIDTokenError { try require(actual==error,stage) }
}
private func expectAny(_ errors:[AxisOpenAIPlanIDTokenError],_ stage:String,_ body:()throws->Void) throws {
    do { try body();try require(false,stage) }
    catch let actual as AxisOpenAIPlanIDTokenError { try require(errors.contains(actual),stage) }
}
private func b64(_ data:Data)->String {
    data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
}
private func json(_ value:Any)throws->Data {
    try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys,.withoutEscapingSlashes])
}

private struct EphemeralRSA {
    let privateKey:SecKey
    let jwk:[String:Any]
    init(kid:String)throws {
        // Explicit nonpermanent attributes, no keychain APIs or file export.
        let attributes:[CFString:Any]=[
            kSecAttrKeyType:kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits:2048,
            kSecAttrIsPermanent:false,
            kSecPrivateKeyAttrs:[kSecAttrIsPermanent:false],
            kSecPublicKeyAttrs:[kSecAttrIsPermanent:false],
        ]
        guard let key=SecKeyCreateRandomKey(attributes as CFDictionary,nil),
              let pub=SecKeyCopyPublicKey(key),
              let bytes=SecKeyCopyExternalRepresentation(pub,nil) as Data?
        else { throw TestFailure.failed }
        privateKey=key
        func item(_ data:Data,_ pos:inout Int,_ tag:UInt8)throws->Data {
            guard pos+2<=data.count,data[pos]==tag else { throw TestFailure.failed }
            pos+=1;var count=Int(data[pos]);pos+=1
            if count&0x80 != 0 {
                let n=count&0x7f;count=0
                guard n>0,n<=4,pos+n<=data.count else { throw TestFailure.failed }
                for _ in 0..<n { count=(count<<8)|Int(data[pos]);pos+=1 }
            }
            guard count>0,pos+count<=data.count else { throw TestFailure.failed }
            let result=Data(data[pos..<(pos+count)]);pos+=count
            return result
        }
        var pos=0
        let seq=try item(bytes,&pos,0x30)
        guard pos==bytes.count else { throw TestFailure.failed }
        pos=0
        let signedN=try item(seq,&pos,2),signedE=try item(seq,&pos,2)
        guard pos==seq.count else { throw TestFailure.failed }
        func uint(_ data:Data)->Data { data.first==0 ? Data(data.dropFirst()) : data }
        let n=uint(signedN),e=uint(signedE)
        guard n.count==256,n.first != 0,e.first != 0 else { throw TestFailure.failed }
        jwk=["kid":kid,"kty":"RSA","alg":"RS256","use":"sig","key_ops":["verify"],"n":b64(n),"e":b64(e)]
    }
    func sign(header:Data,payload:Data)throws->String {
        let prefix=b64(header)+"."+b64(payload)
        guard let signature=SecKeyCreateSignature(privateKey,.rsaSignatureMessagePKCS1v15SHA256,
                                                   Data(prefix.utf8) as CFData,nil) as Data?,
              signature.count==256 else { throw TestFailure.failed }
        return prefix+"."+b64(signature)
    }
}

@main struct Test {
    static func main()throws {
        let current:Int64=1_700_000_100
        let client="oaiapp_synthetic_fixture"
        let nonce=b64(Data(repeating:0x42,count:32))
        let expected=try AxisOpenAIPlanIDTokenExpectation(issuedClientID:client,nonce:nonce,
            attemptStartedAt:current-30,attemptExpiresAt:current+200)
        let returning=try AxisOpenAIPlanIDTokenExpectation(issuedClientID:client,nonce:nonce,
            previousSubject:"synthetic-subject",attemptStartedAt:current-30,attemptExpiresAt:current+200)
        let wrongReturning=try AxisOpenAIPlanIDTokenExpectation(issuedClientID:client,nonce:nonce,
            previousSubject:"other-subject",attemptStartedAt:current-30,attemptExpiresAt:current+200)
        let rsa=try EphemeralRSA(kid:"synthetic-kid")
        let alternate=try EphemeralRSA(kid:"synthetic-other-kid")
        let jwks=try json(["keys":[rsa.jwk,alternate.jwk]])
        let header:[String:Any]=["alg":"RS256","kid":"synthetic-kid","typ":"JWT"]
        let claims:[String:Any]=[
            "iss":AxisOpenAIPlanIDTokenVerifier.issuer,"aud":client,"sub":"synthetic-subject",
            "nonce":nonce,"iat":current-2,"exp":current+3600,"sid":"synthetic-session",
        ]
        func signed(_ h:[String:Any]=header,_ p:[String:Any]=claims,_ signer:EphemeralRSA=rsa)throws->String {
            try signer.sign(header:json(h),payload:json(p))
        }
        func verify(_ token:String,_ keys:Data=jwks,_ expectation:AxisOpenAIPlanIDTokenExpectation=expected,
                    _ now:Int64=current)throws->AxisOpenAIPlanIDTokenVerifier.SyntheticVerification {
            try AxisOpenAIPlanIDTokenVerifier.verifySynthetic(token,syntheticJWKS:keys,expectation:expectation,nowUnixSeconds:now)
        }
        let valid=try signed()
        let evidence=try verify(valid)
        try require(evidence.evidence=="synthetic_signature_validated_not_identity_authorized","synthetic label")
        try require(evidence.claims.issuer==AxisOpenAIPlanIDTokenVerifier.issuer &&
                    evidence.claims.issuedClientID==client && evidence.claims.subject=="synthetic-subject" &&
                    evidence.claims.issuedAt==current-2 && evidence.claims.expiresAt==current+3600 &&
                    evidence.claims.sessionID=="synthetic-session","real RSA signature and exact claims")
        try require(try verify(valid,jwks,returning).claims==evidence.claims,"returning subject matched")
        try expect(.identityMismatch,"returning mismatch"){ _=try verify(valid,jwks,wrongReturning) }
        try expect(.trustUnavailable,"production default denies even valid synthetic token"){
            _=try AxisOpenAIPlanIDTokenVerifier.verifyProduction(valid,expectation:expected,nowUnixSeconds:current)
        }
        try require(AxisOpenAIPlanIDTokenVerifier.issuer=="https://auth.openai.com" &&
                    AxisOpenAIPlanIDTokenVerifier.jwksEndpoint=="https://auth.openai.com/.well-known/jwks.json" &&
                    AxisOpenAIPlanIDTokenVerifier.signingAlgorithm=="RS256","official fixed endpoints and algorithm")
        try expect(.invalidExpectation,"initial registration is not issued client"){
            _=try AxisOpenAIPlanIDTokenExpectation(issuedClientID:"dynamic_agent_client",nonce:nonce,
                attemptStartedAt:current-30,attemptExpiresAt:current+200)
        }
        try expect(.invalidExpectation,"bad expected nonce"){
            _=try AxisOpenAIPlanIDTokenExpectation(issuedClientID:client,nonce:"not-a-nonce",
                attemptStartedAt:current-30,attemptExpiresAt:current+200)
        }

        // Real signing, wrong key, wrong payload/signature, compact framing.
        try expect(.invalidSignature,"wrong RSA signer"){ _=try verify(signed(header,claims,alternate)) }
        let parts=valid.split(separator:".").map(String.init)
        var changed=claims;changed["sub"]="substituted"
        try expect(.invalidSignature,"payload substitution"){
            _=try verify(parts[0]+"."+b64(json(changed))+"."+parts[2])
        }
        try expect(.invalidSignature,"wrong signature length"){ _=try verify(parts[0]+"."+parts[1]+"."+b64(Data(repeating:0,count:255))) }
        try expect(.malformedToken,"padded segment"){ _=try verify(parts[0]+"=."+parts[1]+"."+parts[2]) }
        try expect(.malformedToken,"empty signature"){ _=try verify(parts[0]+"."+parts[1]+".") }
        try expect(.malformedToken,"extra segment"){ _=try verify(valid+".extra") }
        try expect(.malformedToken,"oversized JWT"){ _=try verify(String(repeating:"A",count:65_537)) }
        // Change only discarded low bits of a 256-byte RSA signature's
        // unpadded final character: decoding could otherwise alias bytes.
        let alphabet=Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var sig=Array(parts[2])
        guard let last=sig.last,let index=alphabet.firstIndex(of:last),index%16==0 else {throw TestFailure.failed}
        sig[sig.count-1]=alphabet[index+1]
        try expect(.malformedToken,"noncanonical base64 padding bits"){ _=try verify(parts[0]+"."+parts[1]+"."+String(sig)) }

        for value in ["none","HS256","RS384","ES256"] {
            var h=header;h["alg"]=value
            try expect(.unsupportedHeader,"unsupported alg"){ _=try verify(signed(h)) }
        }
        for key in ["jku","jwk","x5u","x5c","crit","b64","cty"] {
            var h=header;h[key]="synthetic"
            try expect(.unsupportedHeader,"token key/header injection"){ _=try verify(signed(h)) }
        }
        var unsupported=header;unsupported["typ"]="JWE"
        try expect(.unsupportedHeader,"unsupported typ"){ _=try verify(signed(unsupported)) }
        var missing=header;missing.removeValue(forKey:"kid")
        try expect(.unsupportedHeader,"missing kid"){ _=try verify(signed(missing)) }
        var unknown=header;unknown["kid"]="unfamiliar"
        try expect(.unknownSigningKey,"unknown kid"){ _=try verify(signed(unknown)) }
        var noType=header;noType.removeValue(forKey:"typ")
        try require(try verify(signed(noType)).claims.subject=="synthetic-subject","optional typ absent")
        let duplicateHeader=Data(#"{"alg":"RS256","\u0061lg":"RS256","kid":"synthetic-kid"}"#.utf8)
        try expect(.malformedJSON,"escaped duplicate header key"){ _=try verify(rsa.sign(header:duplicateHeader,payload:json(claims))) }

        // Claim validation uses exact signed values, numeric dates preserved.
        for required in ["iss","aud","sub","nonce","iat","exp"] {
            var p=claims;p.removeValue(forKey:required)
            try expect(.invalidClaims,"missing required claim"){ _=try verify(signed(header,p)) }
        }
        for (field,value) in [
            ("iss","https://example.invalid" as Any),("aud","wrong-client" as Any),("sub"," " as Any),
            ("nonce",b64(Data(repeating:1,count:32)) as Any),("iat",true as Any),("exp","1700010000" as Any),
            ("iat",current+6 as Any),("iat",current-36 as Any),("exp",current-3 as Any),
            ("sid","" as Any),("nbf",current+6 as Any),("azp","wrong-client" as Any),
            ("aud",[client,client] as Any),("aud",[client,"other"] as Any),("aud",[client,1] as Any),
        ] {
            var p=claims;p[field]=value
            try expect(.invalidClaims,"invalid signed claim"){ _=try verify(signed(header,p)) }
        }
        var expired=claims;expired["exp"]=current
        try expect(.expired,"strict expiration no expired identity"){ _=try verify(signed(header,expired)) }
        try expect(.expired,"pending attempt expired"){ _=try verify(valid,jwks,expected,current+200) }
        var multi=claims;multi["aud"]=[client,"other-audience"];multi["azp"]=client
        try require(try verify(signed(header,multi)).claims.subject=="synthetic-subject","multi audience exact azp")
        var singleton=claims;singleton["aud"]=[client]
        try require(try verify(signed(header,singleton)).claims.subject=="synthetic-subject","single array audience")
        var withSidOmitted=claims;withSidOmitted.removeValue(forKey:"sid")
        try require(try verify(signed(header,withSidOmitted)).claims.sessionID==nil,"sid optional")
        var noExpiration=claims;noExpiration.removeValue(forKey:"exp")
        let noExp=String(decoding:try json(noExpiration),as:UTF8.self)
        let fractional=Data((String(noExp.dropLast())+",\"exp\":1700003700.0}").utf8)
        let exponent=Data((String(noExp.dropLast())+",\"exp\":17e8}").utf8)
        try expect(.invalidClaims,"fractional numeric date"){ _=try verify(rsa.sign(header:json(header),payload:fractional)) }
        try expect(.invalidClaims,"exponent numeric date"){ _=try verify(rsa.sign(header:json(header),payload:exponent)) }
        let claimText=String(decoding:try json(claims),as:UTF8.self)
        let duplicateClaims=Data((String(claimText.dropLast())+#","\u0069ss":"https://auth.openai.com"}"#).utf8)
        try expect(.malformedJSON,"escaped duplicate claims key"){ _=try verify(rsa.sign(header:json(header),payload:duplicateClaims)) }
        let nestedDuplicate=Data((String(claimText.dropLast())+#","extra":{"a":1,"\u0061":2}}"#).utf8)
        try expect(.malformedJSON,"nested duplicate claims key"){ _=try verify(rsa.sign(header:json(header),payload:nestedDuplicate)) }
        let surrogate=Data((String(claimText.dropLast())+#","extra":"\uD800"}"#).utf8)
        try expect(.malformedJSON,"unpaired surrogate"){ _=try verify(rsa.sign(header:json(header),payload:surrogate)) }
        let tooDeep=Data((String(claimText.dropLast())+",\"extra\":"+String(repeating:"[",count:20)+"0"+String(repeating:"]",count:20)+"}").utf8)
        try expect(.malformedJSON,"depth bound"){ _=try verify(rsa.sign(header:json(header),payload:tooDeep)) }

        // Selection of exact RSA public key from bounded synthetic JWKS.
        try expect(.invalidSigningKeys,"duplicate kid ambiguous"){ _=try verify(valid,json(["keys":[rsa.jwk,rsa.jwk]])) }
        try expect(.unknownSigningKey,"missing matching key"){ _=try verify(valid,json(["keys":[alternate.jwk]])) }
        for (field,value) in [
            ("kty","EC" as Any),("alg","HS256" as Any),("use","enc" as Any),("key_ops",["sign"] as Any),
            ("d","synthetic-private-component" as Any),("x5u","https://example.invalid" as Any),
            ("n","AQ" as Any),("e","Ag" as Any),("e","AAEAAQ" as Any),("e","AQEBAQE" as Any),
        ] {
            var k=rsa.jwk;k[field]=value
            try expect(.invalidSigningKeys,"malformed selected key"){ _=try verify(valid,json(["keys":[k]])) }
        }
        var paddedKey=rsa.jwk;paddedKey["n"]=(rsa.jwk["n"] as! String)+"="
        try expect(.invalidSigningKeys,"noncanonical modulus"){ _=try verify(valid,json(["keys":[paddedKey]])) }
        let j=String(decoding:try json(rsa.jwk),as:UTF8.self)
        let duplicateKey=String(j.dropLast())+#","\u006e":"AQ"}"#
        try expect(.invalidSigningKeys,"duplicate JWK key field"){ _=try verify(valid,Data(("{\"keys\":["+duplicateKey+"]}").utf8)) }
        try expect(.invalidSigningKeys,"duplicate JWKS root"){ _=try verify(valid,Data(("{\"keys\":["+j+"],\"\\u006beys\":["+j+"]}").utf8)) }
        try expect(.invalidSigningKeys,"JWKS size bound"){ _=try verify(valid,Data(repeating:65,count:1_048_577)) }
        print("PASS synthetic SIWC RS256 ID-token verification checks=\(checks), production_trust=false, actual_accounts=0")
    }
}
