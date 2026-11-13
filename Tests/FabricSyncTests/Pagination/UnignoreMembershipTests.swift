import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Testing

/// `sync.unignoreMembership`'s reads (DC 9.9): one `/mutual_rooms` list from a server that advertises v1.19, and room by
/// room otherwise, `UnignoreMembershipKind.batch` rooms a step and never more than `concurrentChecks` reads at once.
/// Weaker oracle: the server is scripted per endpoint (`AdminServer`); the capability test runs the same against tuwunel
/// and Synapse.
struct UnignoreMembershipTests {
    /// The person no longer ignored.
    static let bob = try! UserId("@bob:example.org")
    /// Twelve candidate rooms.
    static let candidates = (0..<12).map { RefetchCandidate(room: try! RoomId("!r\($0):example.org"), stop: try! EventId("$stop\($0)")) }

    /// A server that advertises v1.19 is asked once for the shared rooms, and nothing room by room.
    @Test func aServerOfV119IsAskedForTheSharedRoomsOnce() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetVersions.self, always: .json(#"{"versions":["v1.19"]}"#))
        server.script(GetMutualRooms.self, always: .json(#"{"joined":["!r3:example.org","!elsewhere:example.org"],"count":2}"#))
        let kind = Self.kind(server)

        // Act
        let answer = try await kind.runRemote(.list, Self.payload, trace: .random())

        // Assert
        #expect(answer == .shared([try RoomId("!r3:example.org"), try RoomId("!elsewhere:example.org")]))
        #expect(server.count(of: GetMutualRooms.self) == 1)
        #expect(server.count(of: GetRoomStateWithKey.self) == 0)
    }

    /// A server that advertises less is sent no `/mutual_rooms`, and one that refuses it (`M_UNRECOGNIZED`) reads the
    /// same: both are asked room by room.
    @Test func aServerWithoutTheListIsAskedRoomByRoom() async throws {
        // Arrange
        let older = AdminServer()
        older.script(GetVersions.self, always: .json(#"{"versions":["v1.15"]}"#))
        let refusing = AdminServer()
        refusing.script(GetVersions.self, always: .json(#"{"versions":["v1.19"]}"#))
        refusing.script(GetMutualRooms.self, always: .failure(.rejected(.unrecognized, status: 400)))

        // Act
        let fromOlder = try await Self.kind(older).runRemote(.list, Self.payload, trace: .random())
        let fromRefusing = try await Self.kind(refusing).runRemote(.list, Self.payload, trace: .random())

        // Assert
        #expect(fromOlder == .notServed)
        #expect(older.count(of: GetMutualRooms.self) == 0)
        #expect(fromRefusing == .notServed)
    }

    /// One `check` reads the first `batch` candidates and no others: the rooms whose member read answers are the
    /// members, a 404 is not.
    @Test func aCheckReadsOneBatchAndKeepsTheRoomsThatAnswer() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetRoomStateWithKey.self) { read in
            ["!r1:example.org", "!r6:example.org", "!r9:example.org"].contains(read.roomId.rawValue) ? .json(#"{"membership":"leave"}"#) : .failure(.rejected(.notFound, status: 404))
        }

        // Act
        let answer = try await Self.kind(server).runRemote(.check, Self.payload, trace: .random())

        // Assert
        #expect(UnignoreMembershipKind.batch == 8)
        #expect(answer == .checked(members: [try RoomId("!r1:example.org"), try RoomId("!r6:example.org")], count: 8))
        #expect(server.count(of: GetRoomStateWithKey.self) == 8)
    }

    /// With every member read held, a `check` comes to rest with exactly `concurrentChecks` of them in flight.
    @Test func aCheckNeverHasMoreThanFourReadsInFlight() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetRoomStateWithKey.self, always: .hang)
        let time = ManualTimeSource()
        let kind = Self.kind(server, time: time)

        // Act
        let step = time.activity.root("test.check") { try? await kind.runRemote(.check, Self.payload, trace: .random()) }
        await time.activity.quiescent()
        let inFlight = server.count(of: GetRoomStateWithKey.self)
        step.cancel()
        _ = await step.result

        // Assert
        #expect(UnignoreMembershipKind.concurrentChecks == 4)
        #expect(inFlight == 4)
    }

    /// A membership question about every candidate.
    static let payload = UnignoreMembershipPayload(intent: IntentID.random(), user: bob, candidates: candidates)

    /// The stored versions record a server that advertises v1.15 and lists MSC2666's stable-path flag, as Synapse does:
    /// one `/mutual_rooms` list, and `/versions` is not asked again.
    @Test func theStableFlagInTheStoredVersionsIsFollowedWithoutAskingAgain() async throws {
        // Arrange
        let server = AdminServer()
        server.script(GetMutualRooms.self, always: .json(#"{"joined":["!r3:example.org"],"count":1}"#))
        let stored = Self.recorded(["v1.15"], flags: [MutualRoomsRoute.stableFlag.rawValue: true])

        // Act
        let answer = try await Self.kind(server, versions: stored).runRemote(.list, Self.payload, trace: .random())

        // Assert
        #expect(answer == .shared([try RoomId("!r3:example.org")]))
        #expect(server.count(of: GetVersions.self) == 0)
        #expect(server.count(of: GetMutualRooms.self) == 1)
        #expect(server.count(of: GetRoomStateWithKey.self) == 0)
    }

    /// The route follows v1.19 or the stable-path flag; the unstable-path flag alone, a false flag or neither is not served.
    @Test func theRouteFollowsTheVersionOrTheStableFlag() throws {
        // Arrange
        let stable = MutualRoomsRoute.stableFlag.rawValue
        let offers = [
            SupportedVersions(versions: ["v1.19"]), Self.versions(["v1.12"], flags: [stable: true]), Self.versions(["v1.12"], flags: [stable: false]),
            Self.versions(["v1.12"], flags: ["uk.half-shot.msc2666.query_mutual_rooms": true]), SupportedVersions(versions: ["v1.18"]),
        ]

        // Act
        let routes = offers.map(MutualRoomsRoute.init)

        // Assert
        #expect(routes == [.served, .served, .notServed, .notServed, .notServed])
    }

    /// `versions` with `flags` as `unstable_features`.
    static func versions(_ versions: [String], flags: [String: Bool]) -> SupportedVersions {
        let members = flags.sorted { $0.key < $1.key }.map { JSONObject.Member(key: JSONKey($0.key), value: .bool($0.value)) }
        let document = JSONValue.object(JSONObject(members: [
            JSONObject.Member(key: "versions", value: .array(versions.map { .string($0) })),
            JSONObject.Member(key: "unstable_features", value: .object(JSONObject(members: members))),
        ]))
        return try! SupportedVersions(json: try! JSONDocument.parse(document.encoded()).root)
    }

    /// Stored versions recording `versions` with `flags`.
    static func recorded(_ versions: [String], flags: [String: Bool]) -> AdvertisedVersions {
        AdvertisedVersions(knowledge: .known(Self.versions(versions, flags: flags)))
    }

    /// The kind over `server`, on `time`'s clocks, reading the stored `versions` (none by default, so `/versions` is asked).
    static func kind(
        _ server: AdminServer, time: ManualTimeSource = ManualTimeSource(), versions: AdvertisedVersions = .unknown
    ) -> UnignoreMembershipKind {
        UnignoreMembershipKind(
            sender: server, account: try! AccountKey("00112233445566778899aabbccddeeff"), kinds: IntentKindRegistry(), time: time.timeSource,
            versions: versions)
    }
}
