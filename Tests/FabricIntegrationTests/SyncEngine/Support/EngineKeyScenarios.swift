import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// The steps of the forwarded-key test that drive several parts at once.
enum ForwardedKeyScenario {
    /// Has `bob` send `count` withheld messages into `room`, a round of `perSession` messages (one Megolm session) at a
    /// time while Alice's engine is stopped; every fourth message (indexes 3, 7, ...) is marked in `relevance` as a
    /// notification candidate before Alice's engine syncs the round, so EI records its priority when it first stores
    /// it undecryptable. A round stays under half the live filter's timeline limit, so no response is limited and
    /// every event is placed (a limited response would leave older events behind a gap, never stored or waiting).
    /// Returns the messages in order.
    static func sendWithheld(
        _ count: Int, perSession: Int, from bob: NioPeer, to room: RoomId, owner: EngineOwner, relevance: MarkedRelevance,
        withholdingFrom device: DeviceId, of user: UserId
    ) async throws -> [WithheldMessage] {
        var sent: [WithheldMessage] = []
        while sent.count < count {
            let indexes = sent.count..<min(sent.count + perSession, count)
            let batch = try await bob.sendWithheld(indexes.map { "forwarded \($0)" }, perSession: perSession, to: room, withholdingFrom: device, of: user)
            relevance.mark(zip(indexes, batch).filter { isCandidate($0.0) }.map(\.1.event))
            sent += batch
            guard let last = batch.last?.event else {
                break
            }
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
        }
        return sent
    }

    /// Syncs and runs EI's key queries until Alice's store knows `device` of `user` as cross-signed: each round waits
    /// for the stream to bring a device-list change (a query it queues) and then for the queries to settle, so the
    /// loop advances only on the server's own events (the second device's keys and their signatures may arrive in
    /// separate changes), never on a timer.
    static func learnCrossSigned(_ device: DeviceId, of user: UserId, owner: EngineOwner) async throws {
        while try await !owner.read({ snapshot throws(StoreFailure) in try EngineProbes.crossSignedDeviceKnown(device, of: user, snapshot) }) {
            try await owner.syncOnce { snapshot throws(StoreFailure) in
                let known = try EngineProbes.crossSignedDeviceKnown(device, of: user, snapshot)
                let queued = try !snapshot.query(LiveIntentsOfKind.live, "e2ee.queryKeys%").isEmpty
                return known || queued
            }
            try await owner.settleIntents(prefix: "e2ee.queryKeys")
        }
    }

    /// Records `user`'s published master key as verified on this Mac, as a verification of this Mac with the device that
    /// holds the identity leaves it (EI 1.24): a signature on this Mac's device by a self-signing key the server lists
    /// counts only under a master key this Mac verified itself (C64).
    static func verifyMasterHere(of user: UserId, owner: EngineOwner) async throws {
        let written = try await owner.write { txn throws(StoreFailure) -> PinUpdate in
            guard case .interned(let nid) = try txn.lookup(user), case .found(let stored) = try CrossSigningKeys.key(.master, of: nid, in: txn),
                let master = try? Ed25519PublicKey(validating: stored.publicKey)
            else {
                return .refused
            }
            return try IdentityPins.markVerified(user, master: master, in: &txn)
        }
        guard written == .written else {
            throw ForwardedKeyScenarioError.masterNotStored
        }
    }

    /// Whether the message at `index` is a notification candidate.
    static func isCandidate(_ index: Int) -> Bool {
        index % 4 == 3
    }

    /// Runs `e2ee.redecrypt` chunk by chunk with `limits` until it reports no work; returns the events each chunk
    /// processed.
    static func drainRedecryption(_ owner: EngineOwner, limits: RedecryptLimits) async throws -> [Int] {
        let job = RedecryptJob(decryption: owner.crypto.decryption, limits: limits)
        var processed: [Int] = []
        while case .chunk(let plan) = try await owner.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            switch try await owner.write({ txn throws(StoreFailure) in try job.commit(output, in: &txn) }) {
            case .progressed(let count): processed.append(count)
            case .drained, .discardedStale: return processed
            }
        }
        return processed
    }
}

/// Alice's push rules on the server.
extension EngineFixture {
    /// Mutes `room` for Alice: a `room` push rule with no actions, so its messages never notify.
    func muteRoom(_ room: RoomId) async throws {
        _ = try await net.server.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)", body: ["actions": .array([])]), as: net.alice
        ).requiring(status: 200..<300, path: "pushrules")
    }
}

/// tuwunel's own `/sync` body with its top-level members reordered so `rooms` comes first (attack R2-PERFORMANCE-10:
/// the head sections arrive after the rooms).
struct HeadFirstBody: Sendable {
    /// The reordered body.
    let text: String
    /// Its top-level keys in order.
    let order: [String]
    /// Its `next_batch`.
    let nextBatch: SyncToken
    /// Whether its `account_data` carries `m.push_rules`.
    let carriesPushRules: Bool
    /// The number of its to-device events.
    let toDeviceEvents: Int

    /// Reorders `server`'s body.
    init(server: JSONDocument) throws {
        let root = server.root
        let members = try root.members()
        let reordered = members.filter { $0.key.rawValue == "rooms" } + members.filter { $0.key.rawValue != "rooms" }
        var object: [JSONObject.Member] = []
        for member in reordered {
            object.append(JSONObject.Member(key: member.key, value: try member.value.value()))
        }
        text = String(decoding: JSONValue.object(JSONObject(members: object)).encoded(), as: UTF8.self)
        order = reordered.map(\.key.rawValue)
        nextBatch = try SyncToken(try root.decode(String.self, at: "next_batch"))
        let accountData = try root.member("account_data").member("events").elements()
        carriesPushRules = try accountData.contains { try $0.decode(String.self, at: "type") == "m.push_rules" }
        toDeviceEvents = try root.member("to_device").member("events").elements().count
    }
}

/// Why a forwarded-key scenario could not go on.
enum ForwardedKeyScenarioError: Error {
    /// This Mac stores no master key of its user to verify.
    case masterNotStored
}
