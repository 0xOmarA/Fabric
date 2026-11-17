import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// The corpus parts made only in scenes of their own (`RowPart.coverage`'s `ownScene`): row 19's "This Mac isn't
/// verified", which needs Noor's identity published before Fabric signs in; row 21's sign-in variants, each a scene's
/// own sign-in; and row 14's knock. Each records its parts and expectations and settles until Fabric's store and
/// registry hold them. Row 20's large account is made on the world before Fabric signs in so one first sync carries
/// it, once per process, into `DesignCorpusTemplate`'s `largeAccount` template, which its scenes clone.
extension DesignCorpus {
    /// How many rooms row 20's account is in, spaces aside.
    static let largeRoomCount = 3_000
    /// How many spaces row 20's account is in.
    static let largeSpaceCount = 200
    /// How many of the first sync's room segments (`SegmentBudget.standard`: 100 rooms each) the large account's
    /// skeleton image holds (`DesignTemplate.skeletonImage`): enough rooms to fill the list, far fewer than 3,200.
    static let skeletonImageSegment = 2

    /// Row 20: Noor's first device on `example.org` creates `largeRoomCount` rooms and `largeSpaceCount` spaces through
    /// the world's room creation (`POST /createRoom`) before Fabric signs in; the rooms, then the spaces.
    static func makeLargeAccount(in scene: DesignScene) async throws -> LargeAccount {
        let world = scene.worlds.org
        var rooms: [RoomId] = []
        var spaces: [RoomId] = []
        for number in 1...largeRoomCount {
            rooms.append(try await create(["name": .string("Room " + padded(number, to: 4))], on: world, as: scene.noorAccount))
        }
        for number in 1...largeSpaceCount {
            spaces.append(try await create(["name": .string("Space " + padded(number, to: 3)), "creation_content": ["type": "m.space"]], on: world, as: scene.noorAccount))
        }
        return LargeAccount(rooms: rooms, spaces: spaces)
    }

    /// Row 20's large account in Fabric's store, once Fabric signed in after `makeLargeAccount(in:)`.
    func seedLargeAccount(_ account: LargeAccount) async throws -> CorpusManifest {
        manifest.expect(.summarised(rooms: account.rooms, spaces: account.spaces), for: .largeAccount)
        manifest.made(.largeAccount)
        return try await settledOwnScene("row 20's 3,200 rooms in Fabric's store")
    }

    /// `number` in decimal, zero-padded on the left to `width` digits, so the list sorts the names as numbered.
    private static func padded(_ number: Int, to width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(width - digits.count, 0)) + digits
    }

    /// One `POST /createRoom` of `account` on `world`; the room.
    private static func create(_ body: JSONValue, on world: DesignWorld, as account: ModelAccount) async throws -> RoomId {
        let request = ServerRequest(.post, "/_matrix/client/v3/createRoom", body: .bytes(body.encoded()), caller: .bearer(account.accessToken))
        guard case .answered(let answer) = await world.server.exchange(request), answer.status == 200,
            case .object(let object) = (try? JSONDocument.parse(answer.body).root.value()) ?? .null, case .string(let id) = object[JSONKey("room_id")],
            let room = try? RoomId(id)
        else {
            throw CorpusFailure.world("createRoom of the large account failed")
        }
        return room
    }

    /// Row 19: another device of Noor's, her first one on `example.org`, uploads its keys and publishes her cross-signing
    /// identity, signing itself, before Fabric signs in; Fabric's device then finds an identity that has not verified it.
    static func publishNoorsIdentity(in scene: DesignScene) async throws {
        let other = try InProcessPeer(connection: scene.worlds.org.server, account: scene.noorAccount)
        try await other.uploadKeys(oneTimeKeys: oneTimeKeys)
        try await other.publishCrossSigning()
    }

    /// Row 19's unverified Mac, once Fabric signed in after `publishNoorsIdentity(in:)`: Fabric reads an identity that has
    /// not verified its device, and it stays so once the composition rests, since only the user can verify it (a state
    /// passed through on the way to a silent bootstrap is not this one).
    func seedUnverifiedMac() async throws -> CorpusManifest {
        manifest.expect(.ownDeviceUnverified, for: .health)
        manifest.made(.macNotVerified)
        let settled = try await settledOwnScene("row 19's unverified Mac in Fabric's store")
        await scene.rest()
        return settled
    }

    /// Row 21's `variant`, once the scene signed in through it: the registry holds the account, owned by the runtime.
    func seedSignIn(_ variant: SignInVariant) async throws -> CorpusManifest {
        manifest.expect(.account(session.surface.account.userId), for: .signInVariants)
        manifest.made(variant.part)
        return try await settledOwnScene("row 21's \(variant) account owned")
    }

    /// Row 14's knock, once the corpus seeded the row: File › Join Room's directory form searched for Knock Club, its Ask
    /// to Join (the model's `knock`, inside a scene operation as the button runs it), settled until the form offers
    /// "Request sent" and Fabric's store holds the knock.
    func seedKnock() async throws -> CorpusManifest {
        let room = try room(.knockClub)
        let directory = try await scene.presentDirectory(searching: "Knock", until: room)
        let model = directory.model
        guard let listed = model.state.rooms.first(where: { $0.id == room }) else {
            throw CorpusFailure.fabric("the directory does not list Knock Club")
        }
        await scene.operate("scene.askToJoin") {
            model.knock(listed, message: "")
        }
        try await scene.settle("the directory offering Request sent") { model.offer(for: listed) == .requestSent }
        manifest.expect(.knocked(room), for: .knock)
        manifest.made(.knockRequest)
        return try await settledOwnScene("row 14's knock in Fabric's store")
    }

    /// Settles until Fabric meets every expectation of the manifest; the manifest.
    private func settledOwnScene(_ what: String) async throws -> CorpusManifest {
        let manifest = manifest
        let session = session
        let scene = scene
        do {
            try await scene.settle(what) { (try? await CorpusPresence.unmet(manifest, in: session, scene: scene).isEmpty) ?? false }
        } catch DesignSceneFailure.rested {
            throw CorpusFailure.unmet("\(try await CorpusPresence.unmet(manifest, in: session, scene: scene))")
        }
        return manifest
    }
}

/// Row 20's rooms and spaces.
struct LargeAccount: Sendable {
    /// The rooms.
    let rooms: [RoomId]
    /// The spaces.
    let spaces: [RoomId]
}
