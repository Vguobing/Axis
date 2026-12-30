// Standalone private native secure entry; not registered, launched or exposed
// to Flutter/host IPC. Future trusted signed host must supply configured vault
// and exact authenticated pending attempt. No startup work or clipboard reads.
import Foundation
import AppKit

enum AxisDeepSeekEntryFailure:String,Error,Equatable,Sendable{
    case stateDenied,expired,invalidKey,consentDenied,unavailable,cancelled,saveUnconfirmed
}
enum AxisDeepSeekEntryResult:Sendable,Equatable{
    case verified(AxisDeepSeekNativeCredentialMetadata)
    case failed(AxisDeepSeekEntryFailure)
}
struct AxisDeepSeekEntryPresentation:Sendable,Equatable{
    let handle:UUID
    let metadata:AxisDeepSeekNativeCredentialMetadata
}

// All I/O is behind existing trusted native vault. The worker accepts the
// native-entered value only in private memory; no method-channel/map or logs.
protocol AxisDeepSeekSecureEntryWorking:Sendable{
    func prepare(_ attempt:AxisDeepSeekProvisioningAttempt)throws->AxisDeepSeekNativeCredentialMetadata
    func saveConfirmed(_ metadata:AxisDeepSeekNativeCredentialMetadata,key:String)throws->AxisDeepSeekNativeCredentialMetadata
    func cancel(_ metadata:AxisDeepSeekNativeCredentialMetadata)
}
extension AxisDeepSeekCredentialVault:AxisDeepSeekSecureEntryWorking{
    func saveConfirmed(_ metadata:AxisDeepSeekNativeCredentialMetadata,key:String)throws->AxisDeepSeekNativeCredentialMetadata{
        guard !Task.isCancelled else{throw AxisDeepSeekEntryFailure.cancelled}
        let consent:AxisDeepSeekCredentialConsent
        do{consent=try confirm(metadata,manuallyEnteredKey:key,confirmed:true)}
        catch let e as AxisDeepSeekVaultFailure{
            throw e == .invalidKey ? AxisDeepSeekEntryFailure.invalidKey : AxisDeepSeekEntryFailure.consentDenied
        }catch{throw AxisDeepSeekEntryFailure.unavailable}
        guard !Task.isCancelled else{throw AxisDeepSeekEntryFailure.cancelled}
        do{
            // An add may commit even if the caller cancels or readback fails.
            _ = try provision(metadata,manuallyEnteredKey:key,consent:consent)
        }catch let e as AxisDeepSeekVaultFailure{
            if [.addUnconfirmed,.readbackUnconfirmed,.conflict,.storageUnavailable].contains(e){
                throw AxisDeepSeekEntryFailure.saveUnconfirmed
            }
            throw AxisDeepSeekEntryFailure.consentDenied
        }catch{throw AxisDeepSeekEntryFailure.saveUnconfirmed}
        guard !Task.isCancelled else{throw AxisDeepSeekEntryFailure.saveUnconfirmed}
        do{return try verifyNativeBinding(metadata)}
        catch{throw AxisDeepSeekEntryFailure.saveUnconfirmed}
    }
}

/// One-shot main actor state machine. UI owns the field and clears it before
/// handing value to this coordinator. Native worker is asynchronous so the
/// sheet can close while an OS storage call is in flight; submitted outcome
/// is then conservatively unconfirmed. Late receipt cannot complete a closed
/// handle. Neither this nor the sheet opens another attempt automatically.
@MainActor final class AxisDeepSeekSecureEntryCoordinator{
    typealias Completion=(AxisDeepSeekEntryResult)->Void
    private enum Phase{case idle,awaiting,submitting,terminal}
    private let attempt:AxisDeepSeekProvisioningAttempt
    private let vault:any AxisDeepSeekSecureEntryWorking
    private let clock:()->Int64
    private let uptime:()->TimeInterval
    private var phase:Phase = .idle
    private var presentation:AxisDeepSeekEntryPresentation?
    private var completion:Completion?
    private var worker:Task<AxisDeepSeekEntryResult,Never>?
    private var lastWall:Int64 = -1,lastUp:TimeInterval = -1,deadline:TimeInterval?
    init(attempt:AxisDeepSeekProvisioningAttempt,vault:any AxisDeepSeekSecureEntryWorking,
         clock:@escaping ()->Int64={Int64(Date().timeIntervalSince1970*1000)},
         uptime:@escaping ()->TimeInterval={ProcessInfo.processInfo.systemUptime}){
        self.attempt=attempt;self.vault=vault;self.clock=clock;self.uptime=uptime
    }
    private func times()->(Int64,TimeInterval)?{
        let wall=clock(),up=uptime()
        guard (0...8_640_000_000_000_000).contains(wall),wall>=lastWall,up.isFinite,up>=0,up>=lastUp else{return nil}
        lastWall=wall;lastUp=up;return(wall,up)
    }
    private func remaining()->TimeInterval?{
        guard let deadline,let (wall,up)=times(),wall<attempt.attemptExpiresAt,wall<attempt.authorizationExpiresAt else{return nil}
        let value=min(deadline-up,TimeInterval(min(attempt.attemptExpiresAt-wall,attempt.authorizationExpiresAt-wall))/1000)
        return value>0 ? value:nil
    }
    func begin(completion:@escaping Completion)throws->AxisDeepSeekEntryPresentation{
        guard phase == .idle else{throw AxisDeepSeekEntryFailure.stateDenied}
        guard let (wall,up)=times(),wall<attempt.authorizationExpiresAt,
              wall<attempt.attemptExpiresAt,attempt.attemptExpiresAt-wall<=300_000 else{
            phase = .terminal;throw AxisDeepSeekEntryFailure.expired
        }
        deadline=up+TimeInterval(min(attempt.attemptExpiresAt-wall,attempt.authorizationExpiresAt-wall))/1000
        let metadata:AxisDeepSeekNativeCredentialMetadata
        do{metadata=try vault.prepare(attempt)}
        catch{phase = .terminal;throw AxisDeepSeekEntryFailure.unavailable}
        // A misconfigured trusted worker must not make us cancel another
        // account's attempt merely because it returned the wrong metadata.
        guard metadata.attempt==attempt else{phase = .terminal;throw AxisDeepSeekEntryFailure.unavailable}
        guard remaining() != nil else{phase = .terminal;vault.cancel(metadata);throw AxisDeepSeekEntryFailure.expired}
        let value=AxisDeepSeekEntryPresentation(handle:UUID(),metadata:metadata)
        self.presentation=value;self.completion=completion;phase = .awaiting
        return value
    }
    // Used only by the visible native sheet timer; no automatic provider or
    // storage action. Timer firing while a save is dispatched is uncertain.
    func remainingSeconds(handle:UUID)->TimeInterval?{
        guard presentation?.handle==handle,phase == .awaiting || phase == .submitting else{return nil}
        return remaining()
    }
    @discardableResult func poll(handle:UUID)->Bool{
        guard presentation?.handle==handle,phase == .awaiting || phase == .submitting else{return false}
        if remaining()==nil{
            terminate(.failed(phase == .submitting ? .saveUnconfirmed:.expired),cleanup:true);return false
        }
        return true
    }
    @discardableResult func submit(handle:UUID,manuallyEnteredKey:String,confirmed:Bool)->Bool{
        guard phase == .awaiting,let value=presentation,value.handle==handle else{return false}
        guard confirmed else{terminate(.failed(.cancelled),cleanup:true);return false}
        guard remaining() != nil else{terminate(.failed(.expired),cleanup:true);return false}
        // Publicly documented key grammar is unspecified; mirrored vault
        // bounded printable ASCII guard. Invalid input ends this attempt.
        guard (1...512).contains(manuallyEnteredKey.utf8.count),
              manuallyEnteredKey.utf8.allSatisfy({(33...126).contains($0)}) else{
            terminate(.failed(.invalidKey),cleanup:true);return false
        }
        phase = .submitting
        let vault=self.vault,metadata=value.metadata
        let worker=Task.detached(priority:.userInitiated){()->AxisDeepSeekEntryResult in
            guard !Task.isCancelled else{return .failed(.cancelled)}
            do{
                let result=try vault.saveConfirmed(metadata,key:manuallyEnteredKey)
                guard !Task.isCancelled,result==metadata else{return .failed(.saveUnconfirmed)}
                return .verified(result)
            }catch let error as AxisDeepSeekEntryFailure{return .failed(error)}
            catch{return .failed(.saveUnconfirmed)}
        }
        self.worker=worker
        Task{[weak self] in
            let result=await worker.value
            self?.finish(handle:value.handle,result:result)
        }
        return true
    }
    private func finish(handle:UUID,result:AxisDeepSeekEntryResult){
        guard phase == .submitting,presentation?.handle==handle else{return}
        if remaining()==nil{terminate(.failed(.saveUnconfirmed),cleanup:true);return}
        switch result{
        case .verified(let metadata):
            guard metadata==presentation?.metadata else{terminate(.failed(.saveUnconfirmed),cleanup:true);return}
            // Vault keeps verified metadata until the exact registry callback
            // validates it. Do not call cancel on success.
            terminate(result,cleanup:false)
        case .failed:terminate(result,cleanup:true)
        }
    }
    @discardableResult func cancel(handle:UUID)->Bool{
        guard presentation?.handle==handle,phase == .awaiting || phase == .submitting else{return false}
        terminate(.failed(phase == .submitting ? .saveUnconfirmed:.cancelled),cleanup:true)
        return true
    }
    private func terminate(_ result:AxisDeepSeekEntryResult,cleanup:Bool){
        guard phase != .terminal else{return}
        phase = .terminal
        let old=presentation,onDone=completion
        presentation=nil;completion=nil
        worker?.cancel();worker=nil
        if cleanup,let old{
            let vault=self.vault
            // Exact old attempt only. If OS add holds vault lock, cleanup
            // waits off the main actor; this never deletes a key.
            Task.detached(priority:.utility){vault.cancel(old.metadata)}
        }
        onDone?(result)
    }
}

enum AxisDeepSeekEntryLanguage{case simplifiedChinese,english}
private struct AxisDeepSeekEntryText{
    let title,explanation,fieldLabel,confirm,cancel,account,owner,epoch,runtime,journal,attempt,deadline,authorizationExpiry:String
    init(_ locale:AxisDeepSeekEntryLanguage){
        switch locale{
        case .simplifiedChinese:
            title="添加独立 API 凭据";explanation="在此原生安全字段手动输入本人新建的 DeepSeek API key。仅保管并授权后续余额查询；不会查询、推理或充值。该 key 本身可能具有付费能力。"
            fieldLabel="API key";confirm="确认保管";cancel="取消";account="账户";owner="本地所有者";epoch="凭据代";runtime="主机";journal="日志域";attempt="本次登记";deadline="登记截止";authorizationExpiry="本地授权到期"
        case .english:
            title="Add a separate API credential";explanation="Manually enter your own newly created DeepSeek API key in this native secure field. This stores the credential for a later separately approved balance read. It will not query, run inference or purchase credits. The key itself may allow paid usage."
            fieldLabel="API key";confirm="Confirm storage";cancel="Cancel";account="Account";owner="Local owner";epoch="Credential generation";runtime="Host";journal="Journal";attempt="Enrollment attempt";deadline="Attempt expires";authorizationExpiry="Local authorization expires"
        }
    }
}

/// Standalone native UI. No pasteboard or provider browser access. Caller
/// supplies an already authenticated attempt + configured vault/coordinator;
/// explicit present(on:) is the only entry. Nothing is registered in Runner
/// or called during startup. This source has not been visually launched.
@MainActor final class AxisDeepSeekSecureEntrySheet:NSObject,NSWindowDelegate{
    private let coordinator:AxisDeepSeekSecureEntryCoordinator
    private let text:AxisDeepSeekEntryText
    private let panel:NSPanel
    private let field=NSSecureTextField(string:"")
    private let detail=NSTextField(wrappingLabelWithString:"")
    private let confirmButton:NSButton,cancelButton:NSButton
    private var handle:UUID?,timer:Timer?,observers:[NSObjectProtocol]=[]
    private var completion:((AxisDeepSeekEntryResult)->Void)?
    private weak var parent:NSWindow?
    private var shown=false
    // Parent retains the sheet window, not necessarily this controller. Keep
    // lifecycle ownership until exact completion clears input and releases.
    private var lifetime:AxisDeepSeekSecureEntrySheet?
    init(coordinator:AxisDeepSeekSecureEntryCoordinator,language:AxisDeepSeekEntryLanguage){
        self.coordinator=coordinator;let labels=AxisDeepSeekEntryText(language);text=labels
        panel=NSPanel(contentRect:NSRect(x:0,y:0,width:620,height:430),styleMask:[.titled],backing:.buffered,defer:true)
        confirmButton=NSButton(title:labels.confirm,target:nil,action:nil)
        cancelButton=NSButton(title:labels.cancel,target:nil,action:nil)
        super.init()
        panel.title=labels.title;panel.isReleasedWhenClosed=false;panel.delegate=self
        field.placeholderString=labels.fieldLabel;field.setAccessibilityLabel(labels.fieldLabel)
        field.maximumNumberOfLines=1
        confirmButton.bezelStyle = .rounded;cancelButton.bezelStyle = .rounded
        confirmButton.target=self;confirmButton.action=#selector(confirm)
        cancelButton.target=self;cancelButton.action=#selector(cancel)
        cancelButton.keyEquivalent="\u{1b}"
        // No default Return auto-submit: explicit confirm button only.
        let explanation=NSTextField(wrappingLabelWithString:labels.explanation)
        explanation.textColor = .secondaryLabelColor
        detail.font=NSFont.monospacedSystemFont(ofSize:11,weight:.regular)
        detail.textColor = .secondaryLabelColor
        let label=NSTextField(labelWithString:labels.fieldLabel)
        let buttons=NSStackView(views:[cancelButton,confirmButton]);buttons.orientation = .horizontal;buttons.spacing=10
        let stack=NSStackView(views:[explanation,detail,label,field,buttons]);stack.orientation = .vertical
        stack.alignment = .leading;stack.spacing=16;stack.edgeInsets=NSEdgeInsets(top:24,left:24,bottom:24,right:24)
        stack.translatesAutoresizingMaskIntoConstraints=false
        let content=NSView();panel.contentView=content;content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo:content.trailingAnchor),stack.topAnchor.constraint(equalTo:content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor),
            explanation.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48),
            detail.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48),
            field.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48)])
    }
    private func details(_ p:AxisDeepSeekEntryPresentation)->String{
        let a=p.metadata.attempt
        let format=DateFormatter();format.dateStyle = .medium;format.timeStyle = .medium
        let date:(Int64)->String={format.string(from:Date(timeIntervalSince1970:Double($0)/1000))}
        return ["\(text.account): \(a.accountRef)","\(text.owner): \(a.ownerId)","\(text.epoch): \(a.credentialEpoch)",
                "\(text.runtime): \(a.runtimeId)","\(text.journal): \(a.journalId)",
                "\(text.attempt): \(a.attemptId)","\(text.deadline): \(date(a.attemptExpiresAt))",
                "\(text.authorizationExpiry): \(date(a.authorizationExpiresAt))"].joined(separator:"\n")
    }
    func present(on window:NSWindow,completion:@escaping (AxisDeepSeekEntryResult)->Void)throws{
        guard !shown,NSApp?.isActive==true,window.isVisible,window.attachedSheet==nil else{throw AxisDeepSeekEntryFailure.stateDenied}
        shown=true;parent=window;self.completion=completion
        let presentation:AxisDeepSeekEntryPresentation
        do{presentation=try coordinator.begin{[weak self] result in self?.finish(result)}}
        catch{self.completion=nil;throw error}
        lifetime=self;handle=presentation.handle;detail.stringValue=details(presentation)
        window.beginSheet(panel,completionHandler:{[weak self] _ in self?.cancelFromLifecycle()})
        panel.makeFirstResponder(field)
        if let editor=field.currentEditor() as? NSTextView{editor.allowsUndo=false}
        for event in [NSApplication.didResignActiveNotification,NSApplication.willTerminateNotification,NSWindow.willCloseNotification]{
            let object:Any?=event==NSWindow.willCloseNotification ? window:nil
            observers.append(NotificationCenter.default.addObserver(forName:event,object:object,queue:.main){[weak self] _ in
                MainActor.assumeIsolated{self?.cancelFromLifecycle()}
            })
        }
        let tick=Timer(timeInterval:0.5,repeats:true){[weak self] _ in
            MainActor.assumeIsolated{
                guard let self,let handle=self.handle else{return}
                _ = self.coordinator.poll(handle:handle)
            }
        }
        timer=tick;RunLoop.main.add(tick,forMode:.common)
    }
    private func clearField(){
        // Clear secure editor and backing control; do not read clipboard,
        // expose raw key through a callback or promise RAM zeroization.
        if let editor=field.currentEditor(){editor.string=""}
        field.stringValue=""
        panel.makeFirstResponder(nil);field.stringValue=""
    }
    @objc private func confirm(){
        guard let handle else{return}
        // Commit only after explicit click; a failed field-editor commit
        // never results in submitting a previous backing value.
        guard panel.makeFirstResponder(nil) else{cancelFromLifecycle();return}
        let key=field.stringValue
        clearField()
        field.isEnabled=false;confirmButton.isEnabled=false
        _ = coordinator.submit(handle:handle,manuallyEnteredKey:key,confirmed:true)
    }
    @objc private func cancel(){cancelFromLifecycle()}
    private func cancelFromLifecycle(){
        clearField()
        if let handle{_ = coordinator.cancel(handle:handle)}
    }
    func windowWillClose(_ notification:Notification){cancelFromLifecycle()}
    private func finish(_ result:AxisDeepSeekEntryResult){
        let onDone=completion;completion=nil;handle=nil
        clearField();timer?.invalidate();timer=nil
        for observer in observers{NotificationCenter.default.removeObserver(observer)};observers=[]
        panel.delegate=nil
        if let parent,parent.attachedSheet===panel{parent.endSheet(panel)}
        panel.orderOut(nil)
        lifetime=nil
        onDone?(result)
    }
}
