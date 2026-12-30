// Native AppKit local-scope presenter. Not registered or shown by current app.
// No Flutter/Node key callback, clipboard read, or automatic Return save.
import Foundation
import AppKit

enum AxisLocalProviderLanguage{case simplifiedChinese,english}
private struct LocalProviderText{
    let en:Bool
    init(_ l:AxisLocalProviderLanguage){en=l == .english}
    var cancel:String{en ? "Cancel":"取消"}
    var proceed:String{en ? "Continue":"继续"}
    var save:String{en ? "Save key":"保存密钥"}
    var title:String{en ? "Mac-local provider account":"Mac 本地模型账户"}
    var secureTitle:String{en ? "Save a new private API key":"保存独立 API 密钥"}
    var field:String{en ? "New DeepSeek API key":"本人新建的 DeepSeek API key"}
    var explanation:String{en ? "Enter a newly created key here only. Save grants local custody, not provider login, inference, purchase or a balance request. The key itself may have paid capabilities.":"仅在此原生安全字段输入本人新建的密钥。保存只授权本机保管，不代表服务商登录、推理、充值或余额查询。密钥本身可能具有付费能力。"}
    func date(_ n:Int64)->String{
        let f=DateFormatter();f.dateStyle = .medium;f.timeStyle = .medium;return f.string(from:Date(timeIntervalSince1970:Double(n)/1000))
    }
    func scope(_ s:AxisLocalProviderScope)->String{
        [en ? "Scope: Mac-local account registry (not a project or remote host)":"范围：本机账户台账（不是项目或远程主机）",
         "\(en ? "Installation":"本机安装"): \(s.installationId)",
         "\(en ? "Registry":"本机台账"): \(s.registryId)"].joined(separator:"\n")
    }
    func detail(_ i:AxisLocalProviderIntent)->String{
        var parts=[en ? "Provider: DeepSeek":"服务商：DeepSeek","\(en ? "Intent":"操作编号"): \(i.intentId)"]
        if let a=i.accountRef{parts.append("\(en ? "Account":"账户"): \(a)")}
        if let e=i.credentialEpoch{parts.append("\(en ? "Credential generation":"凭据代际"): \(e)")}
        if let a=i.attemptId{parts.append("\(en ? "Attempt":"申请编号"): \(a)")}
        if let e=i.authorizationExpiresAt{parts.append("\(en ? "Authorization expiry":"授权截止"): \(date(e))")}
        return parts.joined(separator:"\n")
    }
    func consent(_ request:AxisLocalProviderConsentRequest,scope s:AxisLocalProviderScope)->String{
        switch request{
        case .mutation(let i):
            let description:String=switch i.action{
            case .begin:en ? "Create a new local account attempt. No key is read or saved; no provider request.":"创建独立本机账户申请。不读取或保存密钥，不发服务商请求。"
            case .bind:en ? "Continue to the native secure key entry. Saving requires its own explicit confirmation.":"继续进入原生安全输入。保存还需要在原生窗口明确确认。"
            case .cancel:en ? "Cancel this exact attempt. An unknown native save is not proof that a key was never stored; no item is deleted automatically.":"取消本次准确申请。未知保存不证明未写入密钥；不自动删除任何密钥。"
            case .reauthorize:en ? "Begin replacement. Old authorization is disabled immediately; a cancelled replacement does not restore it.":"开始重新授权，旧授权立即停用；取消后不会自动恢复。"
            case .disable:en ? "Disable access on this Mac only. No provider-wide logout or key deletion.":"仅停用本机访问，不注销服务商账户或删除密钥。"
            case .revoke:en ? "Revoke this Mac-local authorization. An already dispatched request cannot be recalled; late results are discarded.":"撤销本机授权。已发送请求无法召回，迟到的结果会丢弃。"
            }
            return [description,scope(s),detail(i)].joined(separator:"\n\n")
        case .refresh(let account,let epoch,let id):
            return [en ? "Allow one official DeepSeek balance GET now? No inference, purchase, automatic polling or account discovery. This API key may have paid capabilities.":"现在允许一次官方 DeepSeek 余额 GET 查询吗？不会推理、购买、自动轮询或发现账户。该 API key 可能具备付费能力。",
                scope(s),"\(en ? "Account":"账户"): \(account)\n\(en ? "Credential generation":"凭据代际"): \(epoch)\n\(en ? "Intent":"操作编号"): \(id)"].joined(separator:"\n\n")
        }
    }
}

/// Native alert/sheet lifetime, private window ownership and exact local
/// scope. Future Runner connects actual native lifecycle before enabling.
/// Tests do not instantiate this presenter or any NSWindow.
@MainActor final class AxisNativeLocalProviderAppKitPresenter:AxisLocalProviderNativePresenter{
    private weak var parent:NSWindow?
    private let text:LocalProviderText
    private var alert:NSAlert?,alertResult:((Bool)->Void)?,sheet:AxisLocalProviderSecureSheet?
    private var observers:[NSObjectProtocol]=[]
    init(parent:NSWindow,language:AxisLocalProviderLanguage){
        self.parent=parent;text=LocalProviderText(language)
        for event in [NSApplication.didResignActiveNotification,NSApplication.willTerminateNotification,NSWindow.willCloseNotification]{
            let object:Any?=event==NSWindow.willCloseNotification ? parent:nil
            observers.append(NotificationCenter.default.addObserver(forName:event,object:object,queue:.main){[weak self] _ in
                MainActor.assumeIsolated{self?.invalidate()}
            })
        }
    }
    deinit{for observer in observers{NotificationCenter.default.removeObserver(observer)}}
    func confirm(scope:AxisLocalProviderScope,request:AxisLocalProviderConsentRequest)async->Bool{
        guard NSApp?.isActive==true,let parent,parent.isVisible,parent.attachedSheet==nil,alert==nil,sheet==nil else{return false}
        let a=NSAlert();a.alertStyle = .warning;a.messageText=text.title;a.informativeText=text.consent(request,scope:scope)
        let cancel=a.addButton(withTitle:text.cancel),proceed=a.addButton(withTitle:text.proceed)
        // Return never accepts a mutation/refresh; native explicit click.
        cancel.keyEquivalent="\u{1b}";proceed.keyEquivalent=""
        alert=a
        return await withCheckedContinuation{continuation in
            alertResult={continuation.resume(returning:$0)}
            a.beginSheetModal(for:parent){[weak self,weak a] result in
                guard let self,let a,self.alert===a else{return}
                let accept=result == .alertSecondButtonReturn && NSApp?.isActive==true && self.parent?.isVisible==true
                self.finishAlert(accept)
            }
        }
    }
    private func finishAlert(_ accept:Bool){
        let done=alertResult;alertResult=nil;alert=nil;done?(accept)
    }
    func presentEntry(scope:AxisLocalProviderScope,intent:AxisLocalProviderIntent,controller:AxisNativeLocalProviderController)async->AxisLocalProviderRecovery{
        guard NSApp?.isActive==true,let parent,parent.isVisible,parent.attachedSheet==nil,alert==nil,sheet==nil,controller.authoritativeScope==scope
        else{return .unknown}
        let next=AxisLocalProviderSecureSheet(controller:controller,scope:scope,intent:intent,text:text)
        sheet=next
        return await withCheckedContinuation{continuation in
            next.present(on:parent){[weak self,weak next] result in
                if let self,let next,self.sheet===next{self.sheet=nil}
                continuation.resume(returning:result)
            }
        }
    }
    func invalidate(){
        if let a=alert{
            let window=a.window
            if let parent,parent.attachedSheet===window{parent.endSheet(window,returnCode:.abort)}
            finishAlert(false)
        }
        sheet?.cancel()
    }
}

@MainActor private final class AxisLocalProviderSecureSheet:NSObject,NSWindowDelegate{
    private let controller:AxisNativeLocalProviderController,scope:AxisLocalProviderScope,intent:AxisLocalProviderIntent,text:LocalProviderText
    private let panel:NSPanel,field=NSSecureTextField(string:""),save:NSButton,stop:NSButton
    private weak var parent:NSWindow?
    private var handle:UUID?,completion:((AxisLocalProviderRecovery)->Void)?,timer:Timer?,shown=false
    init(controller:AxisNativeLocalProviderController,scope:AxisLocalProviderScope,intent:AxisLocalProviderIntent,text:LocalProviderText){
        self.controller=controller;self.scope=scope;self.intent=intent;self.text=text
        panel=NSPanel(contentRect:NSRect(x:0,y:0,width:620,height:465),styleMask:[.titled],backing:.buffered,defer:true)
        save=NSButton(title:text.save,target:nil,action:nil);stop=NSButton(title:text.cancel,target:nil,action:nil)
        super.init()
        panel.title=text.secureTitle;panel.isReleasedWhenClosed=false;panel.delegate=self
        field.placeholderString=text.field;field.setAccessibilityLabel(text.field);field.maximumNumberOfLines=1
        save.bezelStyle = .rounded;stop.bezelStyle = .rounded;save.target=self;stop.target=self
        save.action=#selector(confirmSave);stop.action=#selector(cancelClick)
        save.keyEquivalent="";stop.keyEquivalent="\u{1b}"
        let explanation=NSTextField(wrappingLabelWithString:text.explanation);explanation.textColor = .secondaryLabelColor
        let details=NSTextField(wrappingLabelWithString:text.scope(scope)+"\n"+text.detail(intent))
        details.font=NSFont.monospacedSystemFont(ofSize:11,weight:.regular);details.textColor = .secondaryLabelColor
        let label=NSTextField(labelWithString:text.field),buttons=NSStackView(views:[stop,save]);buttons.orientation = .horizontal;buttons.spacing=10
        let stack=NSStackView(views:[explanation,details,label,field,buttons]);stack.orientation = .vertical
        stack.alignment = .leading;stack.spacing=14;stack.edgeInsets=NSEdgeInsets(top:24,left:24,bottom:24,right:24)
        stack.translatesAutoresizingMaskIntoConstraints=false
        let content=NSView();panel.contentView=content;content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor),
            stack.topAnchor.constraint(equalTo:content.topAnchor),stack.bottomAnchor.constraint(lessThanOrEqualTo:content.bottomAnchor),
            explanation.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48),details.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48),
            field.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48)])
    }
    func present(on window:NSWindow,completion:@escaping(AxisLocalProviderRecovery)->Void){
        guard !shown,NSApp?.isActive==true,window.isVisible,window.attachedSheet==nil else{completion(.unknown);return}
        shown=true;parent=window;self.completion=completion
        do{
            let entry=try controller.prepareNativeEntry(intent,nativeConfirmed:true,completion:{[weak self] r in self?.finish(r)})
            handle=entry.handle
        }catch{finish(.unknown);return}
        window.beginSheet(panel){[weak self] _ in self?.cancel()}
        panel.makeFirstResponder(field)
        if let editor=field.currentEditor() as? NSTextView{editor.allowsUndo=false}
        let timer=Timer(timeInterval:0.5,repeats:true){[weak self] _ in
            MainActor.assumeIsolated{
                guard let self,let handle=self.handle else{return}
                if NSApp?.isActive != true || self.parent?.isVisible != true{self.cancel()}
                else if !self.controller.pollNativeEntry(handle:handle){self.cancel()}
            }
        }
        self.timer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    private func clear(){
        if let editor=field.currentEditor(){editor.string=""}
        field.stringValue="";panel.makeFirstResponder(nil);field.stringValue=""
    }
    @objc private func confirmSave(){
        guard let handle,NSApp?.isActive==true,parent?.isVisible==true else{cancel();return}
        guard panel.makeFirstResponder(nil) else{cancel();return}
        let key=field.stringValue
        clear();field.isEnabled=false;save.isEnabled=false
        // Direct private Swift call with native-entered value, not renderer.
        if !controller.submitNativeEntry(handle:handle,manuallyEnteredKey:key,nativeConfirmed:true){cancel()}
    }
    @objc private func cancelClick(){cancel()}
    func cancel(){
        clear()
        guard completion != nil else{return}
        if let handle{_ = controller.cancelNativeEntry(handle:handle)}
        finish(.unknown)
    }
    func windowWillClose(_ notification:Notification){cancel()}
    private func finish(_ result:AxisLocalProviderRecovery){
        guard let done=completion else{return}
        completion=nil;handle=nil;clear();timer?.invalidate();timer=nil
        panel.delegate=nil
        if let parent,parent.attachedSheet===panel{parent.endSheet(panel)}
        panel.orderOut(nil);done(result)
    }
}
