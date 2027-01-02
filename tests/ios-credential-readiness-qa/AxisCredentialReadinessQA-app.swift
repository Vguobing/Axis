// Separate diagnostic entry. Only UIKit, a hardware-availability observation,
// and the pure classifier are compiled. No storage adapter is linked.
import UIKit
import CryptoKit

@main final class AxisCredentialReadinessQAApp:UIResponder,UIApplicationDelegate{}

@objc(AxisCredentialReadinessQAScene)
final class AxisCredentialReadinessQAScene:UIResponder,UIWindowSceneDelegate{
    var window:UIWindow?
    private let result=UILabel(),details=UILabel()
    private var observers:[NSObjectProtocol]=[]
    func scene(_ scene:UIScene,willConnectTo session:UISceneSession,options connectionOptions:UIScene.ConnectionOptions){
        guard let windowScene=scene as? UIWindowScene,session.role == .windowApplication,window==nil else{return}
        let root=UIViewController();root.view.backgroundColor = .systemBackground
        let title=UILabel();title.text="Axis 独立只读预检";title.font = .preferredFont(forTextStyle:.title2);title.numberOfLines=0
        let info=UILabel();info.numberOfLines=0;info.text="仅观察当前环境，不检查或修改上次合成记录。就绪不代表已获授权。"
        result.numberOfLines=0;details.numberOfLines=0;details.font = .preferredFont(forTextStyle:.body)
        let stack=UIStackView(arrangedSubviews:[title,info,result,details]);stack.axis = .vertical;stack.spacing=20
        stack.translatesAutoresizingMaskIntoConstraints=false;root.view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.leadingAnchor,constant:24),stack.trailingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.trailingAnchor,constant:-24),stack.topAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.topAnchor,constant:24)])
        let window=UIWindow(windowScene:windowScene);window.rootViewController=root;self.window=window;window.makeKeyAndVisible()
        for note in [UIApplication.didBecomeActiveNotification,UIApplication.willResignActiveNotification,
                     UIApplication.protectedDataDidBecomeAvailableNotification,UIApplication.protectedDataWillBecomeUnavailableNotification]{
            observers.append(NotificationCenter.default.addObserver(forName:note,object:nil,queue:.main){[weak self] _ in
                // Notification may precede the observed value transition.
                // Refresh on the main actor after the current event returns.
                Task{@MainActor [weak self] in self?.refresh()}
            })
        }
        refresh()
    }
    func sceneDidBecomeActive(_ scene:UIScene){refresh()}
    func sceneWillResignActive(_ scene:UIScene){refresh()}
    func sceneDidEnterBackground(_ scene:UIScene){refresh()}
    func sceneWillEnterForeground(_ scene:UIScene){refresh()}
    func sceneDidDisconnect(_ scene:UIScene){
        for token in observers{NotificationCenter.default.removeObserver(token)}
        observers=[];window?.rootViewController=nil;window=nil
    }
    private func refresh(){
        let snapshot=AxisCredentialReadinessQA.Snapshot(
            sceneForeground:window?.windowScene.map{$0.activationState == .foregroundActive},
            appActive:UIApplication.shared.applicationState == .active,
            protectedData:UIApplication.shared.isProtectedDataAvailable,
            hardwareAvailable:SecureEnclave.isAvailable,
            bundleID:Bundle.main.bundleIdentifier,
            accessGroup:Bundle.main.object(forInfoDictionaryKey:"AxisCredentialPersistenceQAGroup") as? String)
        result.text="当前环境：\(label(snapshot.overall))"
        details.text=snapshot.rows.map{"\($0.0)：\(label($0.1))"}.joined(separator:"\n\n")
    }
    private func label(_ status:AxisCredentialReadinessQA.Status)->String{
        switch status{case .ready:return "就绪 / READY";case .blocked:return "受阻 / BLOCKED";case .unknown:return "未知 / UNKNOWN"}
    }
}
