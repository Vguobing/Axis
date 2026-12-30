// Real native-local foreground controller source, deliberately unregistered.
// Default constructor is unavailable with ZERO I/O. A trusted signed native
// factory must later supply eligible owner, private ledger, vault and broker;
// tests inject only fake item/transport APIs. No Flutter or Node secret path.
import Foundation

/// Synchronous native policy shared with detached vault and async broker.
/// Never holds its lock while querying the serialized ledger.
final class AxisLocalProviderLivePolicy:@unchecked Sendable{
    let ledger:AxisNativeLocalProviderLedger
    private let lock=NSLock()
    private var active=false,closed=false,refresh:(UUID,AxisDeepSeekBalanceBinding)?
    init(ledger:AxisNativeLocalProviderLedger){self.ledger=ledger}
    func foreground(_ value:Bool){lock.lock();active=value && !closed;if !active{refresh=nil};lock.unlock()}
    func close(){lock.lock();closed=true;active=false;refresh=nil;lock.unlock()}
    private func foregroundNow()->Bool{lock.lock();defer{lock.unlock()};return active && !closed}
    func permitsPending(_ m:AxisDeepSeekNativeCredentialMetadata)->Bool{foregroundNow() && ledger.permitsPending(m) && foregroundNow()}
    func beginRefresh(_ b:AxisDeepSeekBalanceBinding)throws->UUID{
        lock.lock();defer{lock.unlock()}
        guard active,!closed,refresh==nil else{throw AxisLocalProviderError.unavailable}
        let id=UUID();refresh=(id,b);return id
    }
    func finish(_ id:UUID){lock.lock();defer{lock.unlock()};if refresh?.0==id{refresh=nil}}
    private func permits(_ b:AxisDeepSeekBalanceBinding)->Bool{
        lock.lock();defer{lock.unlock()};return active && !closed && refresh?.1==b
    }
    func current(_ b:AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?{
        guard permits(b),let metadata=ledger.currentNativeBinding(b),permits(b) else{return nil};return metadata
    }
    func authorize(_ b:AxisDeepSeekBalanceBinding)->Bool{current(b) != nil}
}

struct AxisLocalProviderEntryHandle:Equatable,Sendable{
    let handle:UUID,accountRef:String,credentialEpoch:Int64,attemptId:String
}
enum AxisLocalProviderAvailability:Sendable,Equatable{case unavailable,ready}
enum AxisLocalProviderRefreshOutcome:Sendable,Equatable{
    case observed(AxisLocalProviderBalance),unavailable(AxisLocalProviderBalanceFailure)
}

@MainActor final class AxisNativeLocalProviderController{
    private struct Dependencies{
        let ledger:AxisNativeLocalProviderLedger,policy:AxisLocalProviderLivePolicy
        let vault:AxisDeepSeekCredentialVault,broker:AxisDeepSeekPrivateBalanceBroker
        let clock:@Sendable ()->Int64
    }
    private struct Entry{
        let ticket:AxisLocalProviderClaimTicket,coordinator:AxisDeepSeekSecureEntryCoordinator
        let handle:UUID,completion:(AxisLocalProviderRecovery)->Void
    }
    private var dependencies:Dependencies?,foreground=false,closed=false,entry:Entry?
    private var refreshTask:Task<AxisLocalProviderRefreshOutcome,Never>?
    private var refreshId:UUID?,snapshot:[String:AxisLocalProviderBalance]=[:]
    // Ordinary ad-hoc/debug build defaults to unavailable. No storage or
    // cryptographic/network action occurs when queried, opened or closed.
    init(){}
    // Trusted local factory seam. Scope/profile and actual process signing
    // must be preflighted by the future native factory; not renderer inputs.
    init(ledger:AxisNativeLocalProviderLedger,policy:AxisLocalProviderLivePolicy,
         vault:AxisDeepSeekCredentialVault,broker:AxisDeepSeekPrivateBalanceBroker,
         clock:@escaping @Sendable ()->Int64={Int64(Date().timeIntervalSince1970*1000)})throws{
        guard policy.ledger===ledger else{throw AxisLocalProviderError.scopeDenied}
        dependencies=Dependencies(ledger:ledger,policy:policy,vault:vault,broker:broker,clock:clock)
    }
    var availability:AxisLocalProviderAvailability{closed || dependencies==nil ? .unavailable:.ready}
    var authoritativeScope:AxisLocalProviderScope?{closed ? nil:dependencies?.ledger.scope}
    private func ready()throws->Dependencies{
        guard !closed,foreground,let dependencies else{throw AxisLocalProviderError.unavailable};return dependencies
    }
    func setForeground(_ value:Bool){
        guard !closed else{return}
        foreground=value;dependencies?.policy.foreground(value)
        if !value{
            snapshot.removeAll()
            refreshTask?.cancel();refreshTask=nil;refreshId=nil
            if let entry{
                _=entry.coordinator.cancel(handle:entry.handle)
                abandon(entry.handle)
            }
        }
    }
    private func abandon(_ handle:UUID){
        guard let old=entry,old.handle==handle else{return}
        entry=nil;dependencies?.ledger.abandon(old.ticket);old.completion(.unknown)
    }
    func close(){
        guard !closed else{return};setForeground(false);closed=true
        if let d=dependencies{d.policy.close();d.ledger.close();Task.detached{d.vault.close()}}
        dependencies=nil
    }
    func list()throws->[AxisLocalProviderAccount]{try ready().ledger.list()}
    func pending()throws->[AxisLocalProviderIntent]{try ready().ledger.pending()}
    func lookup(_ intent:AxisLocalProviderIntent)throws->AxisLocalProviderRecovery{try ready().ledger.lookup(intent)}
    /// Native consent control supplies confirmed, never an untrusted renderer
    /// assertion. Bind uses the private secure-entry path only.
    func mutate(_ i:AxisLocalProviderIntent,nativeConfirmed:Bool)throws->AxisLocalProviderReceipt{
        let d=try ready()
        guard nativeConfirmed,i.action != .bind else{throw AxisLocalProviderError.consentDenied}
        // Cancel any selected entry/read before local authority changes.
        if let active=entry,let account=i.accountRef,active.ticket.intent.accountRef==account{
            _=active.coordinator.cancel(handle:active.handle);abandon(active.handle)
        }
        if let account=i.accountRef{snapshot.removeValue(forKey:account)}
        if let r=refreshId{d.policy.finish(r);refreshTask?.cancel();refreshTask=nil;refreshId=nil}
        let ticket=try d.ledger.claim(i,confirmed:true)
        return try d.ledger.execute(ticket,confirmed:true)
    }
    /// Native UI adapter only. Return public handle metadata; raw secret is
    /// never a MethodChannel field. Durable claim + unique attempt burn +
    /// separate dispatch authorization precede coordinator prepare.
    func prepareNativeEntry(_ i:AxisLocalProviderIntent,nativeConfirmed:Bool,
                            completion:@escaping (AxisLocalProviderRecovery)->Void)throws->AxisLocalProviderEntryHandle{
        let d=try ready()
        guard nativeConfirmed,i.action == .bind,entry==nil else{throw AxisLocalProviderError.consentDenied}
        let ticket=try d.ledger.claim(i,confirmed:true)
        do{
            let a=try d.ledger.authorizeNativeDispatch(ticket,confirmed:true)
            let clock=d.clock
            let c=AxisDeepSeekSecureEntryCoordinator(attempt:a,vault:d.vault,clock:{clock()})
            let p=try c.begin{[weak self] result in self?.finishEntry(ticket,result)}
            entry=Entry(ticket:ticket,coordinator:c,handle:p.handle,completion:completion)
            return AxisLocalProviderEntryHandle(handle:p.handle,accountRef:a.accountRef,credentialEpoch:a.credentialEpoch,attemptId:a.attemptId)
        }catch{d.ledger.abandon(ticket);throw AxisLocalProviderError.unavailable}
    }
    // Called ONLY from future native NSSecureTextField presenter; never a
    // Flutter/Node command. Existing coordinator binds exact manually entered
    // key to consent and clears/rejects stale native session.
    func submitNativeEntry(handle:UUID,manuallyEnteredKey:String,nativeConfirmed:Bool)->Bool{
        guard !closed,foreground,let entry,entry.handle==handle else{return false}
        return entry.coordinator.submit(handle:handle,manuallyEnteredKey:manuallyEnteredKey,confirmed:nativeConfirmed)
    }
    func cancelNativeEntry(handle:UUID)->Bool{
        guard let e=entry,e.handle==handle else{return false}
        let done=e.coordinator.cancel(handle:handle);abandon(handle);return done
    }
    func pollNativeEntry(handle:UUID)->Bool{
        guard foreground,let e=entry,e.handle==handle else{return false};return e.coordinator.poll(handle:handle)
    }
    private func finishEntry(_ ticket:AxisLocalProviderClaimTicket,_ result:AxisDeepSeekEntryResult){
        guard let e=entry,e.ticket===ticket,let d=dependencies else{return}
        entry=nil
        do{
            guard !closed,foreground,case .verified(let metadata)=result,d.policy.permitsPending(metadata) else{throw AxisLocalProviderError.nativeEvidenceDenied}
            // Coordinator already verified exact stored receipt using private
            // vault. Ledger rechecks live attempt and exact proof metadata
            // atomically without ever calling vault while DB lock is held.
            _=try d.ledger.execute(ticket,confirmed:true,evidence:metadata)
            e.completion(try d.ledger.lookup(ticket.intent))
        }catch{d.ledger.abandon(ticket);e.completion(.unknown)}
    }
    /// In-memory display only. A stale observation is never shown as current
    /// after five minutes, revoke, inactivity or generation changes.
    func observed(accountRef:String,credentialEpoch:Int64)throws->AxisLocalProviderBalance?{
        let d=try ready(),now=d.clock()
        guard let s=snapshot[accountRef],s.credentialEpoch==credentialEpoch,(0...8_640_000_000_000_000).contains(now),now>=s.observedAt,
              now-s.observedAt<=300_000,
              try d.ledger.list().contains(where:{$0.accountRef==accountRef&&$0.credentialEpoch==credentialEpoch&&$0.authorization=="configured_not_verified"})
        else{return nil}
        return s
    }
    func refresh(accountRef:String,credentialEpoch:Int64,intentId:String,nativeConfirmed:Bool)async->AxisLocalProviderRefreshOutcome{
        do{
            let d=try ready()
            guard nativeConfirmed,refreshTask==nil else{return .unavailable(.cancelled)}
            let m=try d.ledger.consumeRefresh(accountRef:accountRef,credentialEpoch:credentialEpoch,intentId:intentId,confirmed:true)
            let b=try m.binding,id=try d.policy.beginRefresh(b)
            refreshId=id;snapshot.removeValue(forKey:accountRef)
            let worker=Task{()->AxisLocalProviderRefreshOutcome in
                do{
                    let response=try await d.broker.read(b)
                    guard !Task.isCancelled,d.policy.authorize(b) else{return .unavailable(.cancelled)}
                    return .observed(try parseAxisLocalProviderBalance(response,accountRef:accountRef,credentialEpoch:credentialEpoch,observedAt:d.clock()))
                }catch let e as AxisLocalProviderBalanceFailure{return .unavailable(e)}
                catch let e as AxisDeepSeekBalanceFailure{
                    let kind:AxisLocalProviderBalanceFailure=switch e{
                    case .authorizationDenied,.invalidBinding,.expired:.scopeDenied
                    case .keyUnavailable:.keyUnavailable
                    case .deadline:.providerTimeout
                    case .trustDenied:.trustDenied
                    case .redirectDenied:.redirectDenied
                    case .invalidResponse:.invalidResponse
                    case .cancelled,.busy:.cancelled
                    case .transportUnavailable:.transportUnavailable
                    }
                    return .unavailable(kind)
                }catch{return .unavailable(.transportUnavailable)}
            }
            refreshTask=worker;let result=await worker.value
            guard refreshId==id else{return .unavailable(.cancelled)}
            let current=foreground && !closed && d.policy.authorize(b)
            d.policy.finish(id);refreshTask=nil;refreshId=nil
            guard current else{return .unavailable(.cancelled)}
            if case .observed(let balance)=result{snapshot[accountRef]=balance}
            return result
        }catch{return .unavailable(.cancelled)}
    }
}
