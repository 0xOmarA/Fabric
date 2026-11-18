import FabricAccount
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestTime
import Foundation

@testable import FabricAgentAccess

/// The rooms, people and calls of `search_messages`' tests.
enum SearchWorld {
    /// A room ID.
    static func room(_ name: String) throws -> RoomId {
        try RoomId("!\(name):example.org")
    }

    /// An event ID.
    static func event(_ name: String) throws -> EventId {
        try EventId("$\(name)")
    }

    /// Bob.
    static let bob = AccessWorld.bob

    /// The people the directories know.
    static func people() throws -> [ResolvedPerson] {
        [ResolvedPerson(userID: AccessWorld.bob, displayName: "Bob"), ResolvedPerson(userID: try UserId("@carol:example.org"), displayName: "Carol")]
    }

    /// A message in `room` sent at second `second` of a fixed day.
    static func message(
        _ name: String, in room: RoomId, _ text: String, second: Int64, thread: EventId? = nil, stored: StoredMessage = .asIndexed,
        sender: UserId = AccessWorld.bob
    ) throws -> StandInMessage {
        StandInMessage(
            event: try event(name), room: room, sender: sender, text: text, thread: thread, at: 1_789_000_000_000 + second * 1_000,
            stored: stored)
    }

    /// The catalog holding the tool alone.
    static func catalog() throws -> AccessCatalog {
        try AccessCatalog {
            SearchMessages.self
        }
    }

    /// A server over `standIn` with alice's account granted Read Only under `rooms`, and, with `withBob`, bob's
    /// account under the same client.
    static func server(_ standIn: StandInSearch, rooms: GrantRoomFilter = .everyRoom, withBob: Bool = false) throws -> AccessServer {
        try serverAndWorld(standIn, rooms: rooms, withBob: withBob).server
    }

    /// The server as `server` makes it, and the world behind it, whose quotas and trace a test reads.
    static func serverAndWorld(
        _ standIn: StandInSearch, rooms: GrantRoomFilter = .everyRoom, withBob: Bool = false
    ) throws -> (server: AccessServer, world: CommandWorld) {
        let under = { (grant: AccessGrant) in
            AccessGrant(
                client: grant.client, account: grant.account, user: grant.user, scope: grant.scope, consentedClasses: grant.consentedClasses,
                generation: grant.generation, rooms: rooms)
        }
        var grants = [under(AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read))]
        if withBob {
            grants.append(under(AccessWorld.grant(AccessWorld.bob, key: AccessWorld.bobKey, scope: .read)))
        }
        let world = CommandWorld(reads: standIn)
        let server = world.server(
            try catalog(), standings: ["approved": AccessWorld.approved(grants)],
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.bobKey: AccessWorld.member()], rooms: [:]))
        return (server, world)
    }

    /// The outcome of `search_messages` with the JSON object `arguments`.
    static func search(_ server: AccessServer, _ arguments: String) async throws -> CallOutcome {
        await server.callTool(try AccessWorld.call("search_messages", arguments), for: AccessWorld.peer())
    }
}

extension CallOutcome {
    /// The whole text of the result, for checking that nothing of a hidden conversation appears anywhere in it.
    var resultText: String {
        guard let body, case .text(let text)? = body.content.first else {
            return ""
        }
        return text
    }
}

extension JSONValue {
    /// The member `key` of an object.
    subscript(member key: String) -> JSONValue? {
        guard case .object(let object) = self else {
            return nil
        }
        return object[JSONKey(key)]
    }

    /// The elements of an array.
    var elements: [JSONValue] {
        guard case .array(let values) = self else {
            return []
        }
        return values
    }

    /// The text of a string.
    var text: String? {
        guard case .string(let text) = self else {
            return nil
        }
        return text
    }

    /// The value of an integer.
    var integer: Int64? {
        guard case .number(let number) = self else {
            return nil
        }
        return try? number.int64()
    }
}
