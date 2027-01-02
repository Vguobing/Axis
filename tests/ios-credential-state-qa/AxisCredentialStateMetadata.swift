// Attribute-only exact synthetic QA slot probes. No values, persistent refs,
// arbitrary selectors, enumeration or Keychain mutation APIs.
import Foundation
import Security
import CoreFoundation
import LocalAuthentication
import Darwin

enum AxisCredentialStateMetadata {
    typealias State=AxisCredentialStateQA.Status
    typealias Slot=AxisCredentialStateQA.Slot
    static func query(_ slot:Slot,group:String)->[String:Any]{
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:slot.service,
         kSecAttrAccount as String:slot.account,
         kSecAttrAccessGroup as String:group,
         kSecAttrSynchronizable as String:kSecAttrSynchronizableAny,
         kSecReturnAttributes as String:true,
         kSecMatchLimit as String:kSecMatchLimitAll]
    }
    static func classify(_ code:OSStatus,_ value:Any?,slot:Slot,group:String)->State{
        if code==errSecItemNotFound && value==nil{return .absent}
        guard code==errSecSuccess,let rows=value as? [[String:Any]],rows.count==1,let row=rows.first,
              row[kSecAttrService as String] as? String==slot.service,
              row[kSecAttrAccount as String] as? String==slot.account,
              row[kSecAttrAccessGroup as String] as? String==group,
              row[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              row[kSecAttrGeneric as String] as? Data==slot.marker,
              row[kSecValueData as String]==nil,row[kSecValueRef as String]==nil,row[kSecValuePersistentRef as String]==nil,
              let sync=row[kSecAttrSynchronizable as String] as? NSNumber,
              CFGetTypeID(sync)==CFBooleanGetTypeID(),!sync.boolValue
        else{return .unknown}
        if let supplied=row[kSecClass as String],supplied as? String != kSecClassGenericPassword as String{return .unknown}
        // Numeric zero/missing sync representation is intentionally UNKNOWN:
        // this narrowly scoped diagnostic does not expand query semantics.
        return .present
    }
#if os(iOS)
    // This function is not wired into any app. The future caller must obtain
    // explicit diagnostic consent and recheck live readiness before each read.
    static func exactSlot(_ slot:Slot,expectedGroup:String,confirmed:Bool,ready:()->Bool)->State{
        guard confirmed,ready(),Bundle.main.bundleIdentifier==AxisCredentialReadinessQA.bundleID,
              Bundle.main.object(forInfoDictionaryKey:"AxisCredentialPersistenceQAGroup") as? String==expectedGroup,
              AxisCredentialReadinessQA.Snapshot(sceneForeground:true,appActive:true,protectedData:true,hardwareAvailable:true,bundleID:Bundle.main.bundleIdentifier,accessGroup:expectedGroup).group == .ready
        else{return .unknown}
        var q=query(slot,group:expectedGroup)
        let context=LAContext();context.interactionNotAllowed=true;q[kSecUseAuthenticationContext as String]=context
        var attrs:CFTypeRef?
        let code=SecItemCopyMatching(q as CFDictionary,&attrs)
        guard ready() else{return .unknown}
        return classify(code,attrs,slot:slot,group:expectedGroup)
    }
#endif
}
