// Native-only strict DeepSeek response projection. The raw body/key never
// leaves the native broker/controller. No inference, network or actual provider.
import Foundation
import CoreFoundation

struct AxisLocalProviderMoney:Equatable,Sendable{
    let currency:String,totalBalance:String,grantedBalance:String,toppedUpBalance:String
}
struct AxisLocalProviderBalance:Equatable,Sendable{
    let accountRef:String,credentialEpoch:Int64,observedAt:Int64
    let apiAvailable:Bool
    let balances:[AxisLocalProviderMoney]
    static let source="deepseek_user_balance",meter="api_prepaid_balance"
}
enum AxisLocalProviderBalanceFailure:String,Error,Equatable,Sendable{
    case invalidResponse,authenticationDenied,scopeDenied,paymentRequired,rateLimited,providerUnavailable,providerTimeout,trustDenied,redirectDenied,keyUnavailable,transportUnavailable,cancelled
}

/// The provider uses ordinary JSON (not canonical compact JSON). Reject
/// decoded duplicate object keys before Foundation's ordinary decoder can
/// collapse them. Only the documented value grammar, bounded depth/nodes.
private struct LocalBalanceScan{
    let bytes:[UInt8]
    var offset=0,nodes=0
    mutating func space(){while offset<bytes.count && [9,10,13,32].contains(bytes[offset]){offset+=1}}
    mutating func take(_ c:UInt8)throws{space();guard offset<bytes.count,bytes[offset]==c else{throw AxisLocalProviderBalanceFailure.invalidResponse};offset+=1}
    mutating func string()throws->String{
        space();let start=offset;try take(34)
        while offset<bytes.count{
            let b=bytes[offset];offset+=1
            if b==92{guard offset<bytes.count else{throw AxisLocalProviderBalanceFailure.invalidResponse};offset+=1;continue}
            if b==34{
                let value=try JSONSerialization.jsonObject(with:Data(bytes[start..<offset]),options:.fragmentsAllowed)
                guard let s=value as? String else{throw AxisLocalProviderBalanceFailure.invalidResponse};return s
            }
        }
        throw AxisLocalProviderBalanceFailure.invalidResponse
    }
    mutating func value(_ depth:Int)throws{
        nodes+=1;space();guard depth<=5,nodes<=64,offset<bytes.count else{throw AxisLocalProviderBalanceFailure.invalidResponse}
        switch bytes[offset]{
        case 123:
            offset+=1;space();if offset<bytes.count,bytes[offset]==125{offset+=1;return}
            var keys=Set<String>()
            while true{
                let key=try string();guard keys.insert(key).inserted else{throw AxisLocalProviderBalanceFailure.invalidResponse}
                try take(58);try value(depth+1);space()
                if offset<bytes.count,bytes[offset]==125{offset+=1;return};try take(44)
            }
        case 91:
            offset+=1;space();if offset<bytes.count,bytes[offset]==93{offset+=1;return}
            while true{try value(depth+1);space();if offset<bytes.count,bytes[offset]==93{offset+=1;return};try take(44)}
        case 34:_=try string()
        default:
            // No numeric JSON value is in the documented balance schema.
            // Amounts are precise strings. Foundation validates syntax too.
            for word in ["true","false","null"]{
                let token=Array(word.utf8)
                if offset+token.count<=bytes.count,Array(bytes[offset..<offset+token.count])==token{offset+=token.count;return}
            }
            throw AxisLocalProviderBalanceFailure.invalidResponse
        }
    }
}
func parseAxisLocalProviderBalance(_ response:AxisDeepSeekBalanceResponse,accountRef:String,credentialEpoch:Int64,observedAt:Int64)throws->AxisLocalProviderBalance{
    guard response.binding.accountRef==accountRef,response.binding.credentialEpoch==credentialEpoch,(0...8_640_000_000_000_000).contains(observedAt) else{throw AxisLocalProviderBalanceFailure.scopeDenied}
    switch response.status{
    case 200:break
    case 401:throw AxisLocalProviderBalanceFailure.authenticationDenied
    case 403:throw AxisLocalProviderBalanceFailure.scopeDenied
    case 402:throw AxisLocalProviderBalanceFailure.paymentRequired
    case 429:throw AxisLocalProviderBalanceFailure.rateLimited
    case 408,504:throw AxisLocalProviderBalanceFailure.providerTimeout
    default:throw AxisLocalProviderBalanceFailure.providerUnavailable
    }
    do{
        guard !response.body.isEmpty,response.body.count<=16*1024 else{throw AxisLocalProviderBalanceFailure.invalidResponse}
        var scanner=LocalBalanceScan(bytes:Array(response.body));try scanner.value(0);scanner.space()
        guard scanner.offset==scanner.bytes.count,
              let raw=try JSONSerialization.jsonObject(with:response.body) as? [String:Any],
              Set(raw.keys)==Set(["is_available","balance_infos"]),
              let flag=raw["is_available"] as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID(),
              let rows=raw["balance_infos"] as? [[String:Any]],rows.count<=2 else{throw AxisLocalProviderBalanceFailure.invalidResponse}
        let exp=try NSRegularExpression(pattern:"^-?(?:0|[1-9][0-9]{0,17})(?:\\.[0-9]{1,18})?$")
        var seen=Set<String>(),out=[AxisLocalProviderMoney]()
        for r in rows{
            guard Set(r.keys)==Set(["currency","total_balance","granted_balance","topped_up_balance"]),
                  let currency=r["currency"] as? String,["CNY","USD"].contains(currency),seen.insert(currency).inserted,
                  let total=r["total_balance"] as? String,let grant=r["granted_balance"] as? String,let top=r["topped_up_balance"] as? String,
                  [total,grant,top].allSatisfy({let range=NSRange($0.startIndex...,in:$0);return exp.firstMatch(in:$0,range:range)?.range==range})
            else{throw AxisLocalProviderBalanceFailure.invalidResponse}
            out.append(AxisLocalProviderMoney(currency:currency,totalBalance:total,grantedBalance:grant,toppedUpBalance:top))
        }
        return AxisLocalProviderBalance(accountRef:accountRef,credentialEpoch:credentialEpoch,observedAt:observedAt,apiAvailable:flag.boolValue,balances:out)
    }catch{throw AxisLocalProviderBalanceFailure.invalidResponse}
}
