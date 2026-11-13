internal import Foundation
internal import Security

/// The bridge's own signature (agent access 3.2): its team, from which it builds its requirement on the agent, so a
/// development build talks only to the development agent signed by the same team.
///
/// This is the unsafe island of backbone 1.6 for the bridge: `SecCodeCopySelf`, `SecCodeCopyStaticCode` and
/// `SecCodeCopySigningInformation` take out-pointers; nothing else is here.
///
/// Safety: each out-pointer is a local optional that outlives its call, and Swift owns the object Security returns
/// through it.
enum OwnSignature {
    /// The bridge's team identifier, when it is signed with one.
    static func team() -> String? {
        var code: SecCode?
        guard unsafe SecCodeCopySelf([], &code) == errSecSuccess, let code else {
            return nil
        }
        var staticCode: SecStaticCode?
        guard unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            return nil
        }
        var information: CFDictionary?
        guard unsafe SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
            let info = information as? [String: Any]
        else {
            return nil
        }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
