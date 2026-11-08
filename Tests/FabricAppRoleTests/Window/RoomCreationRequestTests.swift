import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import FabricUI
import Testing

/// The `createRoom` request New Room sends (W12.1, W12.2; R023, R052, R058, owner decision 3; `create_room.yaml`,
/// `spaces.md`): visibility and preset per kind, the address, the space type and a space's `events_default` 100, the
/// encryption state, a space-members rule, the parent of a room created in a space, co-creators and the room version.
struct RoomCreationRequestTests {
    /// The account's server.
    static let server = try! ServerName("fabric.test")
    /// A space.
    static let space = try! RoomId("!space:fabric.test")

    /// One kind of room New Room creates.
    struct Kind: Sendable, CustomTestStringConvertible {
        /// Public or private.
        let visibility: RoomVisibility
        /// A space or a room.
        let isSpace: Bool
        /// Encrypted or not.
        let encrypted: Bool

        /// The case's name.
        var testDescription: String {
            "\(visibility == .publicRoom ? "public" : "private") \(isSpace ? "space" : "room")\(encrypted ? " encrypted" : "")"
        }
    }

    /// Every kind of public or private, room or space, encrypted or not.
    static let kinds: [Kind] = [RoomVisibility.publicRoom, .privateRoom].flatMap { visibility in
        [false, true].flatMap { isSpace in [false, true].map { Kind(visibility: visibility, isSpace: isSpace, encrypted: $0) } }
    }

    /// Each kind sends its visibility and preset, the address, the space type only for spaces, the encryption state only
    /// when encrypted, and `events_default` 100 only for spaces, with nothing else overridden and no room version named.
    @Test(arguments: kinds)
    func newRoomFormSendsTheRequestPerKind(_ kind: Kind) {
        // Arrange
        let spec = CreateRoomSpec(
            name: "Plans", topic: "Weekly", visibility: kind.visibility, encrypted: kind.encrypted, addressLocalPart: "plans", invitees: [], isSpace: kind.isSpace)

        // Act
        let request = RoomCreationRequests.request(for: spec, version: .serverDefault, server: Self.server)

        // Assert
        #expect(request.visibility == (kind.visibility == .publicRoom ? .public : .private))
        #expect(request.preset == (kind.visibility == .publicRoom ? .publicChat : .privateChat))
        #expect(request.roomAliasName == "plans")
        #expect(request.creationContent == (kind.isSpace ? ["type": "m.space"] : nil))
        #expect(request.initialState?.map(\.type) == (kind.encrypted ? ["m.room.encryption"] : []))
        #expect(request.initialState?.first?.content == (kind.encrypted ? ["algorithm": "m.megolm.v1.aes-sha2"] : nil))
        #expect(request.powerLevelContentOverride == (kind.isSpace ? ["events_default": 100] : nil))
        #expect(request.roomVersion == nil)
    }

    /// A room left unnamed (New Group or Room lets the name stay empty, DESIGN.md 3.17.2) sends no `name`, so the
    /// server writes no empty `m.room.name` and the room is named from its members; a named one sends its name.
    @Test func unnamedRoomSendsNoName() {
        // Arrange
        let unnamed = CreateRoomSpec(name: "", topic: nil, visibility: .privateRoom, encrypted: true, addressLocalPart: nil, invitees: [], isSpace: false)
        let named = CreateRoomSpec(name: "Plans", topic: nil, visibility: .privateRoom, encrypted: true, addressLocalPart: nil, invitees: [], isSpace: false)

        // Act
        let requests = [unnamed, named].map { RoomCreationRequests.request(for: $0, version: .serverDefault, server: Self.server) }

        // Assert
        #expect(requests.map(\.name) == [nil, "Plans"])
    }

    /// A room for a space's members, created inside that space with a co-creator in an explicit version, carries the
    /// `restricted` rule naming the space, a canonical `m.space.parent` with the own server, `additional_creators` and
    /// the version.
    @Test func restrictedRoomInASpaceWithACoCreatorWritesItsRuleParentAndCreators() throws {
        // Arrange
        let bob = try UserId("@bob:fabric.test")
        let spec = CreateRoomSpec(
            name: "Plans", topic: nil, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [bob], isSpace: false,
            joining: .spaceMembers(Self.space), place: .inSpace(Self.space), coCreators: [bob])

        // Act
        let request = RoomCreationRequests.request(for: spec, version: .explicit(.v12), server: Self.server)
        let features = RoomCreationRequests.features(of: spec)

        // Assert
        #expect(features == [.restrictedJoinRule, .additionalCreators])
        #expect(request.roomVersion == "12")
        #expect(request.creationContent == ["additional_creators": ["@bob:fabric.test"]])
        #expect(request.initialState?.map(\.type) == ["m.room.join_rules", "m.space.parent"])
        #expect(request.initialState?.map(\.stateKey) == ["", Self.space.rawValue])
        #expect(
            request.initialState?.map(\.content) == [
                ["join_rule": "restricted", "allow": [["type": "m.room_membership", "room_id": "!space:fabric.test"]]],
                ["via": ["fabric.test"], "canonical": true],
            ])
    }
}
