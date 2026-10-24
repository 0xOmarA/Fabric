package import FabricCore
import Foundation

/// Measures the client app behind a connecting process from the kernel's records (agent access 3.5). Nothing the
/// connecting process says or is decides the result: its own record is only where the walk starts, and its declared
/// parent is only a cross-check of the kernel's answer.
package struct ClientMeasurer: Sendable {
    /// The kernel and Security, or a fake table in tests.
    private let table: any ProcessTable
    /// Bundle facts and Electron fuses.
    private let bundles: any BundleReader
    /// The most wrapper steps the walk takes.
    package static let maximumSteps = 3

    /// A measurer over a process table and a bundle reader.
    package init(table: any ProcessTable, bundles: any BundleReader) {
        self.table = table
        self.bundles = bundles
    }

    /// Measures the client behind `peer`, whose hello declared `declaredParent`.
    package func measure(peer: ProcessID, declaredParent: Int32) -> ClientMeasurement {
        do {
            return .measured(try walk(peer: peer, declaredParent: declaredParent))
        } catch {
            return .unidentifiable(error)
        }
    }

    /// The walk of 3.5 steps 1 to 6.
    private func walk(peer: ProcessID, declaredParent: Int32) throws(MeasurementFailure) -> MeasuredClient {
        let peerRecord = try record(peer.pid)
        guard peerRecord.started == peer.started else {
            throw .raced
        }
        guard peerRecord.parent == declaredParent else {
            throw .parentMismatch
        }
        guard peerRecord.parent > 1 else {
            throw .orphan
        }
        var child = peerRecord
        var steps = 0
        var steppedOverShell = false
        while true {
            let parentRecord = try record(child.parent)
            guard parentRecord.started < child.started else {
                throw .startOrder
            }
            let code = try codeRecord(parentRecord.pid)
            try recheck(child, parent: parentRecord)
            if try isWrapper(code, parent: parentRecord) {
                steps += 1
                guard steps <= Self.maximumSteps else {
                    throw .chainTooLong
                }
                guard parentRecord.parent > 1 else {
                    throw .orphan
                }
                steppedOverShell = steppedOverShell || code.trust == .platform
                child = parentRecord
                continue
            }
            return try client(code, process: parentRecord, steps: steps, steppedOverShell: steppedOverShell)
        }
    }

    /// The measured client of the code the walk stopped at.
    private func client(
        _ code: CodeRecord, process: ProcessRecord, steps: Int, steppedOverShell: Bool
    ) throws(MeasurementFailure) -> MeasuredClient {
        let clientCode = code.clientCode
        let bundle = bundles.bundle(containing: code.executable)
        let classification = ClientHostKinds.classify(clientCode, bundle: bundle)
        var kind = classification.kind
        var warnings: Set<MeasurementWarning> = []
        if case .unstable = clientCode {
            warnings.insert(.unsigned)
        }
        if kind == .interpreter, classification.listedName == nil {
            warnings.insert(.unknownPlatformBinary)
        }
        if kind == .application {
            guard process.parent == 1 else {
                throw .applicationNotLaunchedByLaunchd
            }
            if let framework = bundle?.electronFramework, bundles.fuses(framework) != .closed {
                kind = .program
                warnings.insert(.electronRunnableAsNode)
            }
        }
        return MeasuredClient(
            code: clientCode, kind: kind, displayName: Self.displayName(clientCode, bundle: bundle, listed: classification.listedName),
            executable: code.executable, bundlePath: bundle?.path, process: ProcessID(pid: process.pid, started: process.started),
            warnings: warnings, steps: steps, steppedOverShell: steppedOverShell)
    }

    /// The display name rule (3.5): a bundle's own signed or platform main executable shows its sealed bundle name, a
    /// listed identity its table name, other signed or platform code its signing identifier, unsigned code nothing.
    static func displayName(_ code: ClientCode, bundle: BundleFacts?, listed: String?) -> ClientDisplayName {
        switch code {
        case .unstable:
            return .fabricTitle
        case .signed(_, let identifier), .platform(let identifier):
            if let listed {
                return .listed(listed)
            }
            if let bundle, bundle.isOwnMainExecutable, let name = bundle.name {
                return .bundleName(name)
            }
            return .signingIdentifier(identifier.rawValue)
        }
    }

    /// Whether the walk steps over this code: a listed shell, `env` or `login` platform binary, or a binary inside
    /// its own parent's bundle with the same team (Claude Desktop's `Helpers/disclaimer`).
    private func isWrapper(_ code: CodeRecord, parent: ProcessRecord) throws(MeasurementFailure) -> Bool {
        if code.trust == .platform, let identifier = code.identifier, ClientHostKinds.wrappers.contains(identifier.rawValue) {
            return true
        }
        guard let team = code.team, parent.parent > 1 else {
            return false
        }
        let grandparent = try codeRecord(parent.parent)
        guard grandparent.team == team, let bundle = bundles.bundle(containing: grandparent.executable) else {
            return false
        }
        return code.executable.rawValue.hasPrefix(bundle.path + "/") && code.executable != grandparent.executable
    }

    /// The child still has this parent and is still the same process (3.5 step 3): a child's parent pid changes the
    /// moment its parent exits, and a pid is not reused while a process holds it.
    private func recheck(_ child: ProcessRecord, parent: ProcessRecord) throws(MeasurementFailure) {
        let again = try record(child.pid)
        guard again.started == child.started, again.parent == parent.pid else {
            throw .raced
        }
        let parentAgain = try record(parent.pid)
        guard parentAgain.started == parent.started else {
            throw .raced
        }
    }

    /// A process record, or `unreadable`.
    private func record(_ pid: Int32) throws(MeasurementFailure) -> ProcessRecord {
        do {
            return try table.process(pid)
        } catch {
            throw .unreadable
        }
    }

    /// A code record, or `unreadable`.
    private func codeRecord(_ pid: Int32) throws(MeasurementFailure) -> CodeRecord {
        do {
            return try table.code(pid)
        } catch {
            throw .unreadable
        }
    }
}

/// A process instance: its pid and kernel start time, which together name one process (a pid is reused only after
/// its process is gone, and the new one starts later).
package struct ProcessID: Sendable, Hashable {
    /// The pid.
    package let pid: Int32
    /// The start time.
    package let started: ProcessStart

    /// A process instance.
    package init(pid: Int32, started: ProcessStart) {
        self.pid = pid
        self.started = started
    }
}

/// A kernel start time (`pbi_start_tvsec`, `pbi_start_tvusec`).
package struct ProcessStart: Sendable, Hashable, Comparable {
    /// Seconds since 1970.
    package let seconds: UInt64
    /// Microseconds within the second.
    package let microseconds: UInt64

    /// A start time.
    package init(seconds: UInt64, microseconds: UInt64) {
        self.seconds = seconds
        self.microseconds = microseconds
    }

    /// Earlier first.
    package static func < (lhs: ProcessStart, rhs: ProcessStart) -> Bool {
        (lhs.seconds, lhs.microseconds) < (rhs.seconds, rhs.microseconds)
    }
}

/// A process as the kernel reports it (`proc_pidinfo(PROC_PIDTBSDINFO)`).
package struct ProcessRecord: Sendable, Hashable {
    /// The pid.
    package let pid: Int32
    /// `pbi_ppid`.
    package let parent: Int32
    /// The start time.
    package let started: ProcessStart

    /// A record.
    package init(pid: Int32, parent: Int32, started: ProcessStart) {
        self.pid = pid
        self.parent = parent
        self.started = started
    }
}

/// The code of a running process as Security reports it, already checked with `SecCodeCheckValidity`.
package struct CodeRecord: Sendable, Hashable {
    /// Who vouches for it.
    package let trust: CodeTrust
    /// The team identifier, when the signature has one.
    package let team: TeamIdentifier?
    /// The signing identifier, when signed.
    package let identifier: SigningIdentifier?
    /// The code directory hash.
    package let cdhash: CodeDirectoryHash
    /// The main executable.
    package let executable: ExecutablePath
    /// Whether the hardened runtime flag is set.
    package let hardenedRuntime: Bool

    /// A record.
    package init(
        trust: CodeTrust, team: TeamIdentifier?, identifier: SigningIdentifier?, cdhash: CodeDirectoryHash,
        executable: ExecutablePath, hardenedRuntime: Bool
    ) {
        self.trust = trust
        self.team = team
        self.identifier = identifier
        self.cdhash = cdhash
        self.executable = executable
        self.hardenedRuntime = hardenedRuntime
    }

    /// The client code of 3.5: `.platform` for Apple platform binaries, `.signed` only for Developer ID and Mac App
    /// Store signatures with a team, `.unstable` for everything else.
    package var clientCode: ClientCode {
        switch trust {
        case .platform:
            if let identifier {
                return .platform(identifier: identifier)
            }
        case .developerIDOrAppStore:
            if let team, let identifier {
                return .signed(team: team, identifier: identifier)
            }
        case .other:
            break
        }
        return .unstable(cdhash: cdhash, path: executable)
    }
}

/// Who vouches for code.
package enum CodeTrust: Sendable, Hashable {
    /// An Apple platform binary (`anchor apple`).
    case platform
    /// A Developer ID Application or Mac App Store signature.
    case developerIDOrAppStore
    /// Anything else: unsigned, ad-hoc, Apple Development, a Personal Team, a self-made identity.
    case other
}

/// The kernel and Security's view of processes; `SystemProcessTable` in `ProcessCodeCalls.swift`, fakes in tests.
package protocol ProcessTable: Sendable {
    /// A process's record.
    func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord
    /// A running process's code, checked for validity.
    func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord
}

/// Why the table could not answer.
package enum ProcessTableFault: Error, Sendable, Hashable {
    /// No such process.
    case gone
    /// The record or the code could not be read or is not valid.
    case unreadable
}

/// Bundle facts and Electron fuses, from the file system; fakes in tests.
package protocol BundleReader: Sendable {
    /// The facts of the bundle whose `Contents/MacOS` holds `executable`, if any.
    func bundle(containing executable: ExecutablePath) -> BundleFacts?
    /// The fuse state of an Electron framework binary.
    func fuses(_ frameworkBinary: String) -> FuseState
}

/// Reads bundles from the file system.
package struct FileBundleReader: BundleReader {
    /// A reader.
    package init() {}

    /// The bundle of an executable at `<Bundle>.app/Contents/MacOS/<name>`, with its `Info.plist` facts.
    package func bundle(containing executable: ExecutablePath) -> BundleFacts? {
        let url = URL(filePath: executable.rawValue)
        let macOS = url.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents" else {
            return nil
        }
        let bundle = contents.deletingLastPathComponent()
        guard let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
            let plist = try? PropertyListDecoder().decode(InfoPlist.self, from: data)
        else {
            return nil
        }
        let framework = contents.appending(path: "Frameworks/Electron Framework.framework/Electron Framework")
        let hasElectron = FileManager.default.fileExists(atPath: framework.path(percentEncoded: false))
        return BundleFacts(
            path: bundle.path(percentEncoded: false).trimmingSuffix("/"),
            isApplication: plist.CFBundlePackageType == "APPL",
            isOwnMainExecutable: plist.CFBundleExecutable == url.lastPathComponent,
            name: plist.CFBundleDisplayName ?? plist.CFBundleName,
            electronFramework: hasElectron ? framework.path(percentEncoded: false) : nil)
    }

    /// Reads the fuse wire.
    package func fuses(_ frameworkBinary: String) -> FuseState {
        ElectronFuses.read(frameworkBinary: URL(filePath: frameworkBinary))
    }
}

/// The `Info.plist` members the measurement reads; the bundle's signature seals them.
private struct InfoPlist: Decodable {
    /// `APPL` for applications.
    let CFBundlePackageType: String?
    /// The main executable's file name.
    let CFBundleExecutable: String?
    /// The display name.
    let CFBundleDisplayName: String?
    /// The short name.
    let CFBundleName: String?
}

/// The client a connection belongs to, or why none could be named.
package enum ClientMeasurement: Sendable, Hashable {
    /// A measured client.
    case measured(MeasuredClient)
    /// The client cannot be identified and cannot be approved (`client_unidentifiable`).
    case unidentifiable(MeasurementFailure)
}

/// A measured client (agent access 3.5).
package struct MeasuredClient: Sendable, Hashable {
    /// Its code.
    package let code: ClientCode
    /// Its kind.
    package let kind: ClientHostKind
    /// The name Fabric shows.
    package let displayName: ClientDisplayName
    /// Its main executable.
    package let executable: ExecutablePath
    /// Its bundle, when it has one.
    package let bundlePath: String?
    /// The measured process, which the listener watches: its exit closes the connection.
    package let process: ProcessID
    /// What the sheet must warn about.
    package let warnings: Set<MeasurementWarning>
    /// Wrapper steps taken.
    package let steps: Int
    /// Whether the walk stepped over a shell or `login`.
    package let steppedOverShell: Bool

    /// A measured client.
    package init(
        code: ClientCode, kind: ClientHostKind, displayName: ClientDisplayName, executable: ExecutablePath, bundlePath: String?,
        process: ProcessID, warnings: Set<MeasurementWarning>, steps: Int, steppedOverShell: Bool
    ) {
        self.code = code
        self.kind = kind
        self.displayName = displayName
        self.executable = executable
        self.bundlePath = bundlePath
        self.process = process
        self.warnings = warnings
        self.steps = steps
        self.steppedOverShell = steppedOverShell
    }

    /// The client key.
    package var key: ClientKey {
        code.key
    }
}

/// The name Fabric shows for a client (agent access 3.5, "The display name").
package enum ClientDisplayName: Sendable, Hashable {
    /// The sealed `CFBundleDisplayName` or `CFBundleName` of the bundle's own main executable.
    case bundleName(String)
    /// The name in `ClientHostKinds`.
    case listed(String)
    /// The signing identifier of other signed or platform code.
    case signingIdentifier(String)
    /// Unsigned code has no name of its own; Fabric titles it.
    case fabricTitle
}

/// What the sheet must warn about beyond the host kind.
package enum MeasurementWarning: String, Sendable, Hashable, CaseIterable {
    /// The code is unsigned or not vouched for by Apple.
    case unsigned
    /// An Apple platform binary Fabric has no entry for.
    case unknownPlatformBinary
    /// An Electron application whose RunAsNode or NODE_OPTIONS fuse is on, or whose fuses could not be read.
    case electronRunnableAsNode
}

/// Why a client could not be measured (agent access 3.5).
package enum MeasurementFailure: Error, Sendable, Hashable {
    /// The hello's `parent` differs from the kernel's.
    case parentMismatch
    /// The connecting process's parent is launchd (an orphan or a launchd job), which no client is.
    case orphan
    /// A record or code could not be read.
    case unreadable
    /// A parent did not start before its child.
    case startOrder
    /// A process exited or changed parent during the measurement.
    case raced
    /// More than three wrapper steps.
    case chainTooLong
    /// An application whose parent is not launchd.
    case applicationNotLaunchedByLaunchd
    /// The connecting code lacks the hardened runtime the helper is signed with (AA-P2).
    case connectingCodeNotHardened
}

/// Path trimming for bundle facts.
extension String {
    /// The string without one trailing `suffix`.
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > 1 ? String(dropLast(suffix.count)) : self
    }
}
