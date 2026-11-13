import FabricAccount
import FabricCore
import Foundation
import Synchronization

/// A process table the test writes: each pid's record and code, and a hook that runs when a code is read, so a test
/// can make a parent exit or a child change parent in the middle of a measurement.
final class FakeProcessTable: ProcessTable, Sendable {
    /// One fake process.
    struct Entry: Sendable {
        /// Its record.
        var record: ProcessRecord
        /// Its code.
        var code: CodeRecord?
    }

    /// The processes by pid.
    private let entries = Mutex<[Int32: Entry]>([:])
    /// Runs once, the first time the code of the given pid is read.
    private let hooks = Mutex<[Int32: @Sendable (FakeProcessTable) -> Void]>([:])

    /// An empty table.
    init() {}

    /// Adds a process started at `start` seconds.
    @discardableResult
    func add(_ pid: Int32, parent: Int32, start: UInt64, code: CodeRecord?) -> ProcessID {
        let started = ProcessStart(seconds: start, microseconds: 0)
        entries.withLock { $0[pid] = Entry(record: ProcessRecord(pid: pid, parent: parent, started: started), code: code) }
        return ProcessID(pid: pid, started: started)
    }

    /// The process exits: its children are re-parented to launchd.
    func exit(_ pid: Int32) {
        entries.withLock { entries in
            entries[pid] = nil
            for (child, entry) in entries where entry.record.parent == pid {
                entries[child]?.record = ProcessRecord(pid: child, parent: 1, started: entry.record.started)
            }
        }
    }

    /// Changes a process's parent.
    func reparent(_ pid: Int32, to parent: Int32) {
        entries.withLock { entries in
            guard let entry = entries[pid] else {
                return
            }
            entries[pid]?.record = ProcessRecord(pid: pid, parent: parent, started: entry.record.started)
        }
    }

    /// Runs `hook` when the code of `pid` is first read.
    func whenCodeRead(_ pid: Int32, _ hook: @escaping @Sendable (FakeProcessTable) -> Void) {
        hooks.withLock { $0[pid] = hook }
    }

    /// The record.
    func process(_ pid: Int32) throws(ProcessTableFault) -> ProcessRecord {
        guard let entry = entries.withLock({ $0[pid] }) else {
            throw .gone
        }
        return entry.record
    }

    /// The code, running the pid's hook first.
    func code(_ pid: Int32) throws(ProcessTableFault) -> CodeRecord {
        if let hook = hooks.withLock({ $0.removeValue(forKey: pid) }) {
            hook(self)
        }
        guard let entry = entries.withLock({ $0[pid] }) else {
            throw .gone
        }
        guard let code = entry.code else {
            throw .unreadable
        }
        return code
    }
}

/// Bundles the test declares by path.
struct FakeBundles: BundleReader {
    /// Bundles by the executable they hold.
    var bundles: [String: BundleFacts] = [:]
    /// Fuse states by framework binary.
    var fuseStates: [String: FuseState] = [:]

    /// The declared bundle.
    func bundle(containing executable: ExecutablePath) -> BundleFacts? {
        bundles[executable.rawValue]
    }

    /// The declared fuse state, unreadable when undeclared.
    func fuses(_ frameworkBinary: String) -> FuseState {
        fuseStates[frameworkBinary] ?? .unreadable
    }
}

/// Code records for the fixtures.
enum Codes {
    /// A cdhash.
    static let hash = CodeDirectoryHash(bytes: Array(repeating: 0xAB, count: 20))

    /// An Apple platform binary.
    static func platform(_ identifier: String, path: String) -> CodeRecord {
        CodeRecord(
            trust: .platform, team: nil, identifier: SigningIdentifier(identifier), cdhash: hash, executable: ExecutablePath(path),
            hardenedRuntime: true)
    }

    /// Developer ID or Mac App Store code.
    static func vouched(_ identifier: String, team: String, path: String) -> CodeRecord {
        CodeRecord(
            trust: .developerIDOrAppStore, team: TeamIdentifier(team), identifier: SigningIdentifier(identifier), cdhash: hash,
            executable: ExecutablePath(path), hardenedRuntime: true)
    }

    /// Code nobody vouches for, team or not.
    static func other(_ identifier: String?, team: String?, path: String) -> CodeRecord {
        CodeRecord(
            trust: .other, team: team.map(TeamIdentifier.init), identifier: identifier.map(SigningIdentifier.init), cdhash: hash,
            executable: ExecutablePath(path), hardenedRuntime: false)
    }

    /// The genuine helper.
    static let helper = vouched(Channel.tests.bundleIdentifier + ".mcp", team: "FABRIC0001", path: "/Applications/Fabric.app/Contents/Helpers/fabric-mcp")
    /// `/bin/zsh`.
    static let zsh = platform("com.apple.zsh", path: "/bin/zsh")
    /// `/usr/bin/login`.
    static let login = platform("com.apple.login", path: "/usr/bin/login")
    /// `/usr/bin/sudo`.
    static let sudo = platform("com.apple.sudo", path: "/usr/bin/sudo")
    /// Terminal.
    static let terminal = platform("com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
    /// Claude Desktop.
    static let claudeDesktop = vouched(
        "com.anthropic.claudefordesktop", team: "Q6L2SF6YDW", path: "/Applications/Claude.app/Contents/MacOS/Claude")
    /// Claude Desktop's `disclaimer` helper.
    static let disclaimer = vouched(
        "com.anthropic.claudefordesktop.disclaimer", team: "Q6L2SF6YDW", path: "/Applications/Claude.app/Contents/Helpers/disclaimer")
    /// Claude Code's native binary.
    static let claudeCode = vouched("com.anthropic.claude-code", team: "Q6L2SF6YDW", path: "/Users/me/.local/bin/claude")
    /// Node.js from nodejs.org.
    static let node = vouched("org.nodejs.node", team: "HX7739G8FX", path: "/usr/local/bin/node")
}
