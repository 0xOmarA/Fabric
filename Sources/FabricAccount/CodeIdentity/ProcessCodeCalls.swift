package import Foundation
internal import Security

/// The Security calls of the agent-access client measurement (agent access 3.5; CR-W12-49) that answer through an
/// out-pointer: `SecCodeCopyGuestWithAttributes`, `SecCodeCopyStaticCode`, `SecCodeCopySigningInformation` and
/// `SecRequirementCreateWithString`.
///
/// This is the unsafe island of backbone 1.6 for client measurement: Security offers no other form of these calls, and
/// the file holds them and nothing else. Each answers a plain optional; `SystemProcessTable` reads the results.
///
/// Safety: each out-pointer is a local optional that outlives its call, and Swift owns the object Security returns
/// through it.
enum CodeSigningCalls {
    /// The running code of process `pid`, or nil when Security finds no such guest.
    static func guest(pid: Int32) -> SecCode? {
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var guest: SecCode?
        guard unsafe SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess else {
            return nil
        }
        return guest
    }

    /// The code on disk that `code` runs, or nil when Security cannot name it.
    static func staticCode(of code: SecCode) -> SecStaticCode? {
        var staticCode: SecStaticCode?
        guard unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess else {
            return nil
        }
        return staticCode
    }

    /// The signing information of `staticCode` that `flags` asks for, or nil when Security answers none.
    static func signingInformation(of staticCode: SecStaticCode, flags: SecCSFlags) -> [String: Any]? {
        var information: CFDictionary?
        guard unsafe SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess else {
            return nil
        }
        return information as? [String: Any]
    }

    /// The requirement `text` states in the code requirement language, or nil when it does not compile.
    static func requirement(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard unsafe SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else {
            return nil
        }
        return requirement
    }
}

/// Code-signing checks for same-team application updates.
package enum InstalledCodeSignature {
    /// The team of this process, provided it runs as the named product.
    package static func runningTeam(identifier: String) -> String? {
        var running: SecCode?
        guard unsafe SecCodeCopySelf([], &running) == errSecSuccess, let running,
              let code = CodeSigningCalls.staticCode(of: running),
              let info = CodeSigningCalls.signingInformation(of: code, flags: SecCSFlags(rawValue: kSecCSSigningInformation)),
              info[kSecCodeInfoIdentifier as String] as? String == identifier else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Checks the complete bundle's seals, nested code and each architecture against the supplied requirement.
    package static func verifies(_ bundle: URL, requirement text: String) -> Bool {
        var code: SecStaticCode?
        guard unsafe SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              let requirement = CodeSigningCalls.requirement(text) else { return false }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
