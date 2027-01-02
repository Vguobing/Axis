// Independent read-only diagnostic entry, never a production Runner target.
// One process-owned dispatch and verdict survive scene reconnection.
import UIKit
import CryptoKit

@main final class AxisCredentialStateQAApp:UIResponder,UIApplicationDelegate{
    private var root:UIViewController?
    private let dispatch=AxisCredentialStateDispatchQA()
    private let button=UIButton(type:.system)
    private let readinessLabel=UILabel(),resultLabel=UILabel()
    func rootForScene()->UIViewController{
        if let root{return root}
        let root=UIViewController();self.root=root;root.view.backgroundColor = .systemBackground
        let title=UILabel();title.text="Axis 合成记录只读诊断";title.font = .preferredFont(forTextStyle:.title2);title.numberOfLines=0
        let info=UILabel();info.numberOfLines=0;info.text="只检查此独立 QA 的固定合成记录是否存在，不读取正文、不修改授权。当前状态不能推断上次执行阶段。"
        readinessLabel.numberOfLines=0;resultLabel.numberOfLines=0
        resultLabel.text="尚未检测；不会自动读取。"
        button.setTitle("只读检测上次合成记录（一次）",for:.normal)
        button.isEnabled=false;button.addTarget(self,action:#selector(inspectNow),for:.touchUpInside)
        let scroll=UIScrollView();scroll.translatesAutoresizingMaskIntoConstraints=false;root.view.addSubview(scroll)
        let stack=UIStackView(arrangedSubviews:[title,info,readinessLabel,button,resultLabel]);stack.axis = .vertical;stack.spacing=18;stack.translatesAutoresizingMaskIntoConstraints=false;scroll.addSubview(stack)
        let guide=root.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo:guide.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:guide.trailingAnchor),scroll.topAnchor.constraint(equalTo:guide.topAnchor),scroll.bottomAnchor.constraint(equalTo:guide.bottomAnchor),
          stack.leadingAnchor.constraint(equalTo:scroll.contentLayoutGuide.leadingAnchor,constant:24),stack.trailingAnchor.constraint(equalTo:scroll.contentLayoutGuide.trailingAnchor,constant:-24),stack.topAnchor.constraint(equalTo:scroll.contentLayoutGuide.topAnchor,constant:24),stack.bottomAnchor.constraint(equalTo:scroll.contentLayoutGuide.bottomAnchor,constant:-24),stack.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor,constant:-48)])
        refresh();return root
    }
    private func snapshot()->AxisCredentialReadinessQA.Snapshot{
        AxisCredentialReadinessQA.Snapshot(sceneForeground:root?.viewIfLoaded?.window?.windowScene.map{$0.activationState == .foregroundActive},
            appActive:UIApplication.shared.applicationState == .active,
            protectedData:UIApplication.shared.isProtectedDataAvailable,
            hardwareAvailable:SecureEnclave.isAvailable,
            bundleID:Bundle.main.bundleIdentifier,
            accessGroup:Bundle.main.object(forInfoDictionaryKey:"AxisCredentialPersistenceQAGroup") as? String)
    }
    func refresh(){
        let s=snapshot()
        readinessLabel.text="环境：\(readinessText(s.overall))\n"+s.rows.map{"\($0.0)：\(readinessText($0.1))"}.joined(separator:" · ")
        button.isEnabled=dispatch.canDispatch(s)
        // No reader or dispatch is called on refresh/scene activation.
    }
    @objc private func inspectNow(){
        let initial=snapshot()
        guard dispatch.canDispatch(initial),let group=initial.accessGroup else{refresh();return}
        button.isEnabled=false
        let ready={ [unowned self] in
            let s=self.snapshot()
            return s.overall == .ready && s.accessGroup==group && s.bundleID==AxisCredentialReadinessQA.bundleID
        }
        let reader=AxisCredentialStateQA.Reader(
            markers:{AxisCredentialStateMarkers.exactMarkers(expectedGroup:group,confirmed:true,ready:ready)},
            slot:{AxisCredentialStateMetadata.exactSlot($0,expectedGroup:group,confirmed:true,ready:ready)})
        guard dispatch.run(readiness:{[unowned self] in self.snapshot()},confirmed:true,reader:reader) else{refresh();return}
        if let result=dispatch.result{
            let names=["最终选择标记","暂存选择标记","初始操作标记"]
            let markerLines=zip(names,result.markers).map{"\($0.0)：\(stateText($0.1))"}
            let slots=result.bearerSlots.enumerated().map{"合成槽 \($0.offset+1)：\(stateText($0.element))"}
            resultLabel.text=(["当前只读结果（不是历史阶段或授权证明）"]+markerLines+["合成安装密钥槽：\(stateText(result.installationKey))"]+slots+["本进程已完成一次检测；不会重试。"]).joined(separator:"\n")
        }else{resultLabel.text="本次检测未知 / UNKNOWN。无法推断上次执行阶段；本进程不重试。"}
        refresh()
    }
    private func readinessText(_ s:AxisCredentialReadinessQA.Status)->String{
        switch s{case .ready:return "就绪";case .blocked:return "受阻";case .unknown:return "未知"}
    }
    private func stateText(_ s:AxisCredentialStateQA.Status)->String{
        switch s{case .absent:return "当前未发现";case .present:return "当前元数据存在";case .unknown:return "未知"}
    }
}

@objc(AxisCredentialStateQAScene)
final class AxisCredentialStateQAScene:UIResponder,UIWindowSceneDelegate{
    var window:UIWindow?
    private var observers:[NSObjectProtocol]=[]
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options connectionOptions:UIScene.ConnectionOptions){
        guard let windowScene=scene as? UIWindowScene,session.role == .windowApplication,
              let app=UIApplication.shared.delegate as? AxisCredentialStateQAApp else{return}
        let root=app.rootForScene();guard root.viewIfLoaded?.window==nil else{return}
        let window=UIWindow(windowScene:windowScene);window.rootViewController=root;self.window=window;window.makeKeyAndVisible()
        for note in [UIApplication.didBecomeActiveNotification,UIApplication.willResignActiveNotification,UIApplication.protectedDataDidBecomeAvailableNotification,UIApplication.protectedDataWillBecomeUnavailableNotification]{
            observers.append(NotificationCenter.default.addObserver(forName:note,object:nil,queue:.main){[weak app] _ in
                Task{@MainActor [weak app] in app?.refresh()}
            })
        }
        app.refresh()
    }
    private func refresh(){(UIApplication.shared.delegate as? AxisCredentialStateQAApp)?.refresh()}
    func sceneDidBecomeActive(_ scene:UIScene){refresh()}
    func sceneWillResignActive(_ scene:UIScene){refresh()}
    func sceneDidEnterBackground(_ scene:UIScene){refresh()}
    func sceneWillEnterForeground(_ scene:UIScene){refresh()}
    func sceneDidDisconnect(_ scene:UIScene){
        for token in observers{NotificationCenter.default.removeObserver(token)}
        observers=[];window?.rootViewController=nil;window=nil;refresh()
    }
}
