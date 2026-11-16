import FabricAccount
import FabricCore
import FabricJSON
import FabricMCP
import FabricSearch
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
    static func message(_ name: String, in room: RoomId, _ text: String, second: Int64, thread: EventId? = nil) throws -> StandInMessage {
        StandInMessage(event: try event(name), room: room, sender: AccessWorld.bob, text: text, thread: thread, at: 1_789_000_000_000 + second * 1_000)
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
        let classes = Set(ActionClass.allCases.filter { ScopeAdmission.admission(of: $0, at: .read) != .refused })
        var grants = [
            AccessGrant(
                client: AccessWorld.client, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .read, consentedClasses: classes, generation: 1,
                rooms: rooms)
        ]
        if withBob {
            grants.append(
                AccessGrant(
                    client: AccessWorld.client, account: AccessWorld.bobKey, user: AccessWorld.bob, scope: .read, consentedClasses: classes, generation: 1,
                    rooms: rooms))
        }
        return CommandWorld(reads: standIn).server(
            try catalog(), standings: ["approved": AccessWorld.approved(grants)],
            facts: FixedFacts(accounts: [AccessWorld.aliceKey: AccessWorld.member(), AccessWorld.bobKey: AccessWorld.member()], rooms: [:]))
    }

    /// The outcome of `search_messages` with the JSON object `arguments`.
    static func search(_ server: AccessServer, _ arguments: String) async throws -> CallOutcome {
        await server.callTool(try AccessWorld.call("search_messages", arguments), for: AccessWorld.peer())
    }
}

extension CallOutcome {
    /// The structured result of a successful call.
    var structured: JSONValue? {
        guard let body, body.status == .success else {
            return nil
        }
        return body.structured
    }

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
