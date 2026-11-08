import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratch
import Foundation
import Synchronization

/// This Mac as the custody check and the identity gate see it, with the two changes the gate tests make: a
/// reboot (a new boot session, backbone F20) and a move to another Mac (another host UUID, as Migration
/// Assistant or a disk clone leaves a store).
final class SwitchableHost: HostIdentitySource {
    /// The current host UUID and boot session bytes.
    private let state = Mutex(HostState(host: Array(repeating: 0x5A, count: 16), boot: SwitchableHost.randomBoot()))

    /// A Mac in its first boot session.
    init() {}

    /// This Mac's UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: state.withLock { $0.host })
    }

    /// The current boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: state.withLock { $0.boot })
    }

    /// The current boot session as the store records it.
    func bootSessionID() throws -> BootSessionID {
        try BootSessionID(bytes: state.withLock { $0.boot })
    }

    /// Starts a new boot session.
    func reboot() {
        state.withLock { $0.boot = Self.randomBoot() }
    }

    /// Becomes another Mac (and boots it).
    func becomeAnotherMac() {
        state.withLock { state in
            state.host = Array(repeating: 0xA5, count: 16)
            state.boot = Self.randomBoot()
        }
    }

    /// Sixteen random bytes.
    private static func randomBoot() -> [UInt8] {
        Array(UUID().uuidString.utf8.prefix(16))
    }
}

/// The host's identity bytes.
private struct HostState {
    /// The host UUID.
    var host: [UInt8]
    /// The boot session.
    var boot: [UInt8]
}

/// A process-signal sink that drops what is posted.
struct QuietGateSignals: ProcessSignals {
    /// Drops `signal`.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// No incoming signals.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        .ended()
    }
}

/// A copy of a folder taken while nothing has it open, as a backup tool, Finder or a sync folder takes one.
struct FolderSnapshot: Sendable {
    /// Where the copy lives.
    let copy: URL

    /// Copies `folder` into a fresh scratch folder.
    static func take(_ folder: URL, named name: String) throws -> FolderSnapshot {
        let copy = try TestScratch.newFolder(named: name).appending(path: "copy", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: folder, to: copy)
        return FolderSnapshot(copy: copy)
    }

    /// Replaces `folder` with the copy.
    func restore(to folder: URL) throws {
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.copyItem(at: copy, to: folder)
    }
}
