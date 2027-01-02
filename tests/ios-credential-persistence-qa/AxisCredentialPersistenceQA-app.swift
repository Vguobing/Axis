// Standalone UIKit application entry, intentionally not in Runner.xcodeproj.
// Build only this app + exact seven native sources listed in the test script.
import UIKit

@main final class AxisCredentialPersistenceQAApp:UIResponder,UIApplicationDelegate {
    var window:UIWindow?
    private var controller:AxisCredentialPersistenceQA?
    private var operationAttempted=false
    private let createButton=UIButton(type:.system)
    private let verifyButton=UIButton(type:.system)
    private let result=UILabel()
    func application(_ application:UIApplication,didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?=nil)->Bool{
        let root=UIViewController(),window=UIWindow(frame:UIScreen.main.bounds);self.window=window;window.rootViewController=root
        root.view.backgroundColor = .systemBackground
        let title=UILabel();title.text="Axis 独立身份存储 QA";title.font = .preferredFont(forTextStyle:.title2);title.numberOfLines=0
        let info=UILabel();info.numberOfLines=0;info.text="合成数据，不联网。先创建一次，完全退出应用后重新打开，再验证。不操作天枢正式授权。"
        result.numberOfLines=0;result.text="尚未执行任何存储操作"
        createButton.setTitle("① 创建合成身份（仅一次）",for:.normal);createButton.addTarget(self,action:#selector(createNow),for:.touchUpInside)
        verifyButton.setTitle("② 冷启动验证 + 注入24小时",for:.normal);verifyButton.addTarget(self,action:#selector(verifyNow),for:.touchUpInside)
        let stack=UIStackView(arrangedSubviews:[title,info,createButton,verifyButton,result]);stack.axis = .vertical;stack.spacing=24;stack.translatesAutoresizingMaskIntoConstraints=false;root.view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.leadingAnchor,constant:24),stack.trailingAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.trailingAnchor,constant:-24),stack.topAnchor.constraint(equalTo:root.view.safeAreaLayoutGuide.topAnchor,constant:24)])
        window.makeKeyAndVisible();return true
    }
    private func current()throws->AxisCredentialPersistenceQA{
        let ready={UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable}
        guard ready() else{throw AxisCredentialPersistenceQAFailure.denied}
        if let controller{return controller}
        let group=try AxisCredentialPersistenceQA.checkedGroup(bundleID:Bundle.main.bundleIdentifier,group:Bundle.main.object(forInfoDictionaryKey:"AxisCredentialPersistenceQAGroup") as? String)
        let keys=try AxisSecureInstallationKeyStorage(appPrivateAccessGroup:group,protectedDataAvailable:ready)
        let value=AxisCredentialPersistenceQA(keys:keys,selection:AxisV2SelectionFileStore(available:ready),vault:{clock in
            try AxisV2CredentialVault(appPrivateAccessGroup:group,protectedDataAvailable:ready,keyStore:keys,clock:clock)
        })
        controller=value;return value
    }
    private func beginOperation()->Bool{
        guard !operationAttempted else{return false}
        operationAttempted=true
        createButton.isEnabled=false;verifyButton.isEnabled=false
        return true
    }
    @objc private func createNow(){
        guard beginOperation() else{return}
        do{try current().create();result.text="CREATE PASS（仅合成）· 请完全退出，再启动验证"}
        catch{result.text="CREATE BLOCKED / UNKNOWN · 本进程已停止；不重试、不清理"}
    }
    @objc private func verifyNow(){
        guard beginOperation() else{return}
        do{try current().verify();result.text="VERIFY PASS（仅合成）· 同一硬件签名、选择和凭据；24h边界拒绝旧凭据。验收结束"}
        catch{result.text="VERIFY BLOCKED / UNKNOWN · 本进程已停止；不修复、不重试"}
    }
}
