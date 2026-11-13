internal import FabricCore
internal import Foundation
internal import Security

/// The kernel's and Security's answers about running processes (agent access 3.5; CR-W12-49): FabricCore's
/// `ProcessKernel.record(of:)` (`proc_pidinfo` with `PROC_PIDTBSDINFO`) for the parent pid and start time, and
/// `SecCodeCopyGuestWithAttributes`, `SecCodeCheckValidity` and `SecCodeCopySigningInformation` for the code.
///
/// The calls that answer through out-pointers live in the unsafe islands of backbone 1.6 (`ProcessKernel`,
/// `CodeSigningCalls`); this table only reads their plain results.
package struct SystemProcessTable: ProcessTable {
    /// The system table.
    package init() {}

    /// `pbi_ppid` and the start time of `pid`.
    package func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        guard let record = ProcessKernel.record(of: pid) else {
            throw .gone
        }
        return ProcessRecord(
            pid: pid, parent: record.parent,
            started: ProcessStart(seconds: record.startSeconds, microseconds: record.startMicroseconds))
    }

    /// The validated code of `pid`, with who vouches for it.
    package func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        guard let code = CodeSigningCalls.guest(pid: pid) else {
            throw .gone
        }
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            throw .unreadable
        }
        guard let staticCode = CodeSigningCalls.staticCode(of: code) else {
            throw .unreadable
        }
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSDynamicInformation)
        guard let info = CodeSigningCalls.signingInformation(of: staticCode, flags: flags) else {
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
        guard let requirement = CodeSigningCalls.requirement(text) else {
            return false
        }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
