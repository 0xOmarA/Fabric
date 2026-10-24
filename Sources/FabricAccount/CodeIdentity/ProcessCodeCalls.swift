internal import Darwin
internal import Foundation
internal import Security

/// The kernel's and Security's answers about running processes (agent access 3.5; CR-W12-49): `proc_pidinfo` with
/// `PROC_PIDTBSDINFO` for the parent pid and start time, and `SecCodeCopyGuestWithAttributes`, `SecCodeCheckValidity`
/// and `SecCodeCopySigningInformation` for the code.
///
/// This is the unsafe island of backbone 1.6 for client measurement: these calls take out-pointers and buffers, and
/// the file holds them and nothing else. Results leave it as plain values.
package struct SystemProcessTable: ProcessTable {
    /// The system table.
    package init() {}

    /// `pbi_ppid` and the start time of `pid`.
    package func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        let written = unsafe proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
        guard written == size else {
            throw .gone
        }
        return ProcessRecord(
            pid: pid, parent: Int32(bitPattern: info.pbi_ppid),
            started: ProcessStart(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec))
    }

    /// The validated code of `pid`, with who vouches for it.
    package func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        var guest: SecCode?
        guard unsafe SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let code = guest else {
            throw .gone
        }
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            throw .unreadable
        }
        var staticCode: SecStaticCode?
        guard unsafe SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else {
            throw .unreadable
        }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        guard unsafe SecCodeCopySigningInformation(staticCode, flags, &information) == errSecSuccess,
            let info = information as? [String: Any]
        else {
            throw .unreadable
        }
        guard let executable = (info[kSecCodeInfoMainExecutable as String] as? URL)?.path(percentEncoded: false) else {
            throw .unreadable
        }
        let unique = (info[kSecCodeInfoUnique as String] as? Data).map(Array.init) ?? []
        let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        return CodeRecord(
            trust: Self.trust(of: code), team: (info[kSecCodeInfoTeamIdentifier as String] as? String).map(TeamIdentifier.init),
            identifier: (info[kSecCodeInfoIdentifier as String] as? String).map(SigningIdentifier.init),
            cdhash: CodeDirectoryHash(bytes: unique), executable: ExecutablePath(executable),
            hardenedRuntime: codeFlags & 0x10000 != 0)
    }

    /// Who vouches for running code: an Apple platform binary passes `anchor apple`; Developer ID and Mac App Store
    /// code passes `anchor apple generic` with either leaf marker; nothing else is vouched for.
    private static func trust(of code: SecCode) -> CodeTrust {
        if satisfies(code, "anchor apple") {
            return .platform
        }
        if satisfies(code, developerIDOrAppStore) {
            return .developerIDOrAppStore
        }
        return .other
    }

    /// The Developer ID Application and Mac App Store leaf markers under Apple's generic anchor.
    static let developerIDOrAppStore =
        "anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.13] or certificate leaf[field.1.2.840.113635.100.6.1.9])"

    /// Whether running code satisfies a requirement written in the code requirement language.
    private static func satisfies(_ code: SecCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard unsafe SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            return false
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
