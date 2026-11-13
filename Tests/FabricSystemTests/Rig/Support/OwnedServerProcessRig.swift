import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A `ProcessRig` over a tuwunel of its own, for a configuration the farm refuses to share
/// (`ConfigurationSharing.exclusive`): the large account's prebuilt database (`LargeAccount`), whose seeded users every
/// test starting from it would act as, or the real media rate limit. Hosts, listeners, the manual clocks and the
/// timeline are `ProcessRig`'s own; only the server differs. It is started for the rig and stopped with it, and its
/// folder is kept when the body failed.
///
/// ```swift
/// let large = try await LargeAccount.prepare(suite: "system")
/// try await OwnedServerProcessRig.with(variant: large.variant) { rig in
///     let agent = try await rig.launch(.agent)
///     let account = try await rig.signIn(large.manifest.main, through: agent)
/// }
/// ```
typealias OwnedServerProcessRig = ServedProcessRig<OwnedRigServer>

/// The server of an `OwnedServerProcessRig`.
struct OwnedRigServer: ProcessRigServer {
    /// The server, which no other test reaches.
    let instance: TuwunelInstance

    /// A listener in front of the server that forwards every token: there is no other tenant to guard against.
    func hostListener() async throws -> FaultProxy {
        try await FaultProxy.start(upstream: instance.baseURL, clock: .virtual, longPoll: .virtual)
    }

    /// Registers a user at the server.
    func registerUser(prefix: String) async throws -> TestAccount {
        try await instance.registerUser(prefix: prefix)
    }

    /// The server's numbered run folder, which names it in the run.
    var reportName: String {
        "owned-\(instance.directory.deletingLastPathComponent().lastPathComponent)-\(instance.directory.lastPathComponent)"
    }
}

extension ServedProcessRig where Server == OwnedRigServer {
    /// The rig's server.
    var instance: TuwunelInstance {
        server.instance
    }

    /// Runs `body` on a rig over a server of `variant` started for it, whose hosts run `binary`, and tears the rig and
    /// the server down whether `body` returned or threw. A variant the farm shares is refused with
    /// `ProcessRigFailure.shareableConfiguration` before any server starts: such a test takes a tenant (`ProcessRig`).
    static func with<Result: Sendable>(
        variant: InstanceVariant, binary: HostBinary = .built, storeSyncs: RigStoreSyncs = .skippedUnlessKilled, test: String = #function,
        file: String = #fileID, isolation: isolated (any Actor)? = #isolation, _ body: (OwnedServerProcessRig) async throws -> Result
    ) async throws -> Result {
        guard case .exclusive = variant.configuration.sharing else {
            throw ProcessRigFailure.shareableConfiguration
        }
        let instance = try await TuwunelInstance.start(variant)
        let outcome: Swift.Result<Result, any Error>
        do {
            let rig = try await OwnedServerProcessRig(server: OwnedRigServer(instance: instance), binary: binary, storeSyncs: storeSyncs)
            outcome = await run(rig, test: test, file: file, body)
        } catch {
            outcome = .failure(error)
        }
        switch outcome {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try outcome.get()
    }

    /// Sends an event of `type` with `content` to `room` as `sender` directly at the server, never through a host;
    /// returns its event ID.
    @discardableResult
    func send(_ type: String, _ content: JSONValue, to room: RoomId, as sender: TestAccount) async throws -> EventId {
        let response = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/\(type)/\(UUID().uuidString.lowercased())", body: content),
            as: sender
        ).requiring(status: 200..<300, path: "send")
        return try response.document().root.decode(EventId.self, at: "event_id")
    }
}
