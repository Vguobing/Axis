// Isolated native ADR0010 coordinator. No app/channel registration, no
// automatic restore, re-pair, rotate, proof, or storage. All dependencies
// are trusted native code; only synthetic fixtures inject fake transport.
// Enrollment and remember are distinct explicit consents.
import Foundation

enum AxisV2CoordinatorFailure:String,Error,Equatable {
    case stateDenied, consentDenied, legacyDenied, preflightDenied, proofDenied
    case submitDenied, outcomeUnknown, enrolledUnverified
    case saveDenied, saveUnconfirmed, cancelled
}

struct AxisV2EnrollmentSummary:Sendable {
    let scope:AxisPinnedRemoteScope
    let actorId:String
    let name:String
    let actorCreatedAt:Int64
    let credentialIssuedAt:Int64
    let expiresAt:Int64
    // No bearer or private proof. Verified in-memory result, not saved.
}

@MainActor final class AxisV2EnrollmentCoordinator {
    private enum Phase {case idle,preparing,prepared,signing,submitting,verifying,verified,saving,terminal}
    private let invitation:AxisEnrollmentV2Invitation
    private let name:String
    private let signer:AxisInstallationProofSigner
    private let enrollment:AxisNativeEnrollmentTransport
    private let verifierFactory:(AxisNativeEnrollmentReceipt)->AxisNativeVerifiedActorState
    private let vault:AxisV2CredentialVault
    private let clock:()->Int64
    private var phase:Phase = .idle
    private var verifiedScope:AxisPinnedRemoteScope?
    private var verifier:AxisNativeVerifiedActorState?
    private var evidence:AxisV2CredentialEvidence?

    init(invitation:AxisEnrollmentV2Invitation,name:String,signer:AxisInstallationProofSigner,vault:AxisV2CredentialVault){
        self.invitation=invitation;self.name=name;self.signer=signer;self.vault=vault
        self.enrollment=AxisNativeEnrollmentTransport(invitation:invitation)
        self.verifierFactory={AxisNativeVerifiedActorState(receipt:$0)}
        self.clock={Int64(Date().timeIntervalSince1970*1000)}
    }
    // Fixture seam only. The signer, enrollment, verifier and vault remain
    // their real existing implementations; injection supplies isolated I/O.
    init(invitation:AxisEnrollmentV2Invitation,name:String,signer:AxisInstallationProofSigner,vault:AxisV2CredentialVault,
         enrollment:AxisNativeEnrollmentTransport,verifierFactory:@escaping (AxisNativeEnrollmentReceipt)->AxisNativeVerifiedActorState,
         clock:@escaping ()->Int64){
        self.invitation=invitation;self.name=name;self.signer=signer;self.vault=vault
        self.enrollment=enrollment;self.verifierFactory=verifierFactory;self.clock=clock
    }

    private func end(){phase = .terminal;evidence=nil;verifiedScope=nil}
    func close()async{
        end()
        let current=verifier;verifier=nil
        await enrollment.close()
        if let current{await current.close()}
    }

    // Public pinned identity/capability only. No key or bearer access.
    // Caller displays exact returned scope/invitation/mode/target/name for
    // independent explicit consent before calling enroll.
    func prepare(timeout:TimeInterval=7)async throws->AxisPinnedRemoteScope{
        guard phase == .idle else{throw AxisV2CoordinatorFailure.stateDenied}
        phase = .preparing
        do{
            try AxisEnrollmentTranscript.validateName(name)
            let scope=try await enrollment.prepare(timeout:timeout)
            guard phase == .preparing,!Task.isCancelled else{throw AxisV2CoordinatorFailure.cancelled}
            guard scope==invitation.scope else{throw AxisV2CoordinatorFailure.preflightDenied}
            verifiedScope=scope;phase = .prepared;return scope
        }catch{
            let cancelled=phase != .preparing || Task.isCancelled
            await close()
            throw cancelled ? AxisV2CoordinatorFailure.cancelled : AxisV2CoordinatorFailure.preflightDenied
        }
    }

    // A caller can decline by never invoking enroll or by closing. A generic
    // yes is not enough: approval must match this exact prepared invitation.
    // Legacy authorization is intentionally selected by the caller and never
    // discovered by matching display name, scanning storage or trying tokens.
    func enroll(approval:AxisEnrollmentApproval,legacy:AxisLegacyEnrollmentAuthorization?=nil,
                selectedSession:String?=nil,timeout:TimeInterval=7)async throws->AxisV2EnrollmentSummary{
        guard phase == .prepared,let scope=verifiedScope else{throw AxisV2CoordinatorFailure.stateDenied}
        phase = .signing
        if let selectedSession {
            let range=NSRange(selectedSession.startIndex...,in:selectedSession)
            guard let pattern=try? NSRegularExpression(pattern:"[a-zA-Z0-9-]{1,128}"),
                  pattern.firstMatch(in:selectedSession,range:range)?.range==range else{
                await close();throw AxisV2CoordinatorFailure.consentDenied
            }
        }
        guard timeout.isFinite,timeout>0,timeout<=30 else{await close();throw AxisV2CoordinatorFailure.consentDenied}
        guard approval.matches(invitation,name:name,scope:scope),!Task.isCancelled else{
            await close();throw AxisV2CoordinatorFailure.consentDenied
        }
        let at=clock()
        do{try invitation.requireLive(at:at)}catch{await close();throw AxisV2CoordinatorFailure.consentDenied}
        if invitation.mode == .bindLegacy{
            guard let legacy,legacy.matches(invitation,now:at) else{await close();throw AxisV2CoordinatorFailure.legacyDenied}
        }else if legacy != nil{
            await close();throw AxisV2CoordinatorFailure.legacyDenied
        }
        // Synchronous real signer validates persisted installation key and
        // local proof; it never creates replacement keys during rotation.
        let proof:AxisEnrollmentV2Proof
        do{proof=try signer.proof(invitation:invitation,name:name,verifiedScope:scope,approval:approval)}
        catch{await close();throw AxisV2CoordinatorFailure.proofDenied}
        guard phase == .signing,!Task.isCancelled else{await close();throw AxisV2CoordinatorFailure.cancelled}
        phase = .submitting
        let receipt:AxisNativeEnrollmentReceipt
        do{
            receipt=try await enrollment.submit(proof:proof,approval:approval,legacy:legacy,timeout:timeout)
        }catch{
            // Only the enrollment transport knows its dispatch boundary. If
            // cancellation races with submission, conservatively retain unknown.
            let unknown=phase != .submitting || Task.isCancelled ||
                (error as? AxisNativeEnrollmentFailure) == .outcomeUnknown
            await close()
            throw unknown ? AxisV2CoordinatorFailure.outcomeUnknown : AxisV2CoordinatorFailure.submitDenied
        }
        // Receipt confirms 201 from the host, but not an authenticated actor
        // nor storage. Never re-submit if the following checks fail.
        guard phase == .submitting,!Task.isCancelled else{await close();throw AxisV2CoordinatorFailure.enrolledUnverified}
        phase = .verifying
        let stateVerifier=verifierFactory(receipt);verifier=stateVerifier
        do{
            let state=try await stateVerifier.verify(selectedSession:selectedSession,timeout:timeout)
            guard phase == .verifying,!Task.isCancelled else{throw AxisV2CoordinatorFailure.enrolledUnverified}
            let checked=try AxisV2CredentialEvidence(receipt:receipt,proof:proof,state:state,legacy:legacy)
            verifier=nil;evidence=checked;phase = .verified
            return AxisV2EnrollmentSummary(scope:receipt.scope,actorId:receipt.actorId,name:receipt.name,
                actorCreatedAt:receipt.createdAt,credentialIssuedAt:receipt.credentialIssuedAt,expiresAt:receipt.expiresAt)
        }catch{await close();throw AxisV2CoordinatorFailure.enrolledUnverified}
    }

    // Separate explicit remember decision, after verified actor summary.
    // The vault binds this exact record and prior slot. Attempt once; any
    // post-call uncertainty is reported, without deleting/replacing/retrying.
    func save(confirmed:Bool,previous:AxisV2CredentialLocator?=nil)throws->AxisV2CredentialLocator{
        guard phase == .verified,let evidence else{throw AxisV2CoordinatorFailure.stateDenied}
        guard confirmed else{throw AxisV2CoordinatorFailure.saveDenied}
        phase = .saving
        defer{end()}
        let consent:AxisV2CredentialStorageConsent
        do{consent=try AxisV2CredentialStorageConsent(evidence:evidence,confirmed:confirmed,previous:previous)}
        catch{throw AxisV2CoordinatorFailure.saveDenied}
        do{return try vault.save(evidence,consent:consent)}
        catch{
            if let failure=error as? AxisV2CredentialFailure,
               [.malformed,.scopeDenied,.actorDenied,.proofDenied,.keyUnavailable,.keyMismatch,.expired,.consentDenied,.priorDenied,.staleSelection,.capacity,.absent].contains(failure){
                throw AxisV2CoordinatorFailure.saveDenied
            }
            // Conflict can occur on duplicate add/race; an arbitrary Keychain
            // failure might occur after add. Do not guess commit or retry.
            throw AxisV2CoordinatorFailure.saveUnconfirmed
        }
    }
}
