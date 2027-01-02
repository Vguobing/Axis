// Pure categorical readiness only. No filesystem, Keychain, cryptographic
// operations, prior diagnostic state or authorization decisions.
enum AxisCredentialReadinessQA {
    static let bundleID="com.axis.qa.credentialPersistence.6b3d875d"
    enum Status:String{case ready,blocked,unknown
        init(_ observed:Bool?){self=observed.map{$0 ? .ready:.blocked} ?? .unknown}
    }
    struct Snapshot{
        let sceneForeground:Bool?,appActive:Bool?,protectedData:Bool?,hardwareAvailable:Bool?
        let bundleID:String?,accessGroup:String?
        // The declared group is only a format/config preflight, never proof
        // that OS signing or Keychain permission is present.
        var group:Status{
            if let bundleID,bundleID != AxisCredentialReadinessQA.bundleID{return .blocked}
            if let accessGroup{
                let suffix="."+AxisCredentialReadinessQA.bundleID
                guard accessGroup.hasSuffix(suffix),
                      accessGroup.utf8.count==10+suffix.utf8.count,
                      let prefix=accessGroup.split(separator:".",omittingEmptySubsequences:false).first,
                      prefix.utf8.count==10,
                      prefix.utf8.allSatisfy({(65...90).contains($0)||(48...57).contains($0)}) else{return .blocked}
            }
            guard bundleID != nil,accessGroup != nil else{return .unknown};return .ready
        }
        var rows:[(String,Status)]{
            [("前台场景",Status(sceneForeground)),("应用活动",Status(appActive)),
             ("保护数据",Status(protectedData)),("硬件安全区",Status(hardwareAvailable)),("专用配置格式",group)]
        }
        var overall:Status{
            let statuses=rows.map{$0.1}
            if statuses.contains(.blocked){return .blocked}
            return statuses.contains(.unknown) ? .unknown:.ready
        }
    }
}
