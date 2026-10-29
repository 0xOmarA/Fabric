import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// Go to New Room's one gate (DESIGN [C60], owner decision 15; the A32 extra): no valid successor offers nothing, a
/// joined successor opens, a full account's offer follows the successor's summary under [C60]'s join conditions, a
/// guest's follows the successor's guest access, and anything not known offers the join.
struct SuccessorGateTests {
    /// The successor.
    static let successor = try! RoomId("!new:new.example")
    /// A room the user is joined to.
    static let team = try! RoomId("!team:example.org")
    /// A room the store knows by name, which the user is not in.
    static let named = try! RoomId("!named:example.org")
    /// A room the store does not know.
    static let stranger = try! RoomId("!stranger:example.org")
    /// The user's server.
    static let server = try! ServerName("example.org")

    /// The link to the successor, joined or not.
    static func link(joined: Bool) -> SuccessorLink {
        SuccessorLink(
            room: successor, tombstoneSender: try! UserId("@admin:new.example"), body: "moved", tombstone: nil,
            membership: joined ? .known(.joined) : .unknown(.notYetLoaded))
    }

    /// A summary of the successor with `rule`, `allowed` rooms and `version`.
    static func summary(_ rule: String?, allowed: [RoomId] = [], version: String? = "11") -> SuccessorSummary {
        .read(
            RoomPreviewSummary(
                id: successor, name: nil, topic: nil, alias: nil, joinedMembers: 1, worldReadable: false, guestsCanJoin: false, avatar: nil,
                joinRule: rule.map { JoinRule(wireValue: $0) }, allowedRooms: allowed, roomType: nil, roomVersion: version, membership: nil))
    }

    /// The facts of a full account on a server advertising `versions` and offering versions 1 to 11 and the custom
    /// `org.example.v13`, with `summary`.
    static func member(_ summary: SuccessorSummary, versions: [String] = ["v1.15"]) throws -> SuccessorFacts {
        let available = (1...11).map { (JSONKey("\($0)"), RoomVersionStability.stable) } + [(JSONKey("org.example.v13"), RoomVersionStability.unstable)]
        let offered = ServerRoomVersions.advertised(RoomVersionsCapability(defaultVersion: try RoomVersionId("11"), available: JSONMap(Dictionary(uniqueKeysWithValues: available))))
        return SuccessorFacts(
            access: .member, server: server, versions: .known(SupportedVersions(versions: versions)), roomVersions: .known(offered), summary: summary,
            guestAccess: .unknown, joinedRooms: [team], namedRooms: [named])
    }

    /// A guest's facts with `guestAccess`.
    static func guest(_ guestAccess: SuccessorGuestAccess) -> SuccessorFacts {
        SuccessorFacts(
            access: .guest, server: server, versions: .unknown(.notYetLoaded), roomVersions: .unknown(.notYetLoaded), summary: .notRead,
            guestAccess: guestAccess, joinedRooms: [], namedRooms: [])
    }

    /// One summary and the offer it gives.
    struct GateCase: Sendable, CustomTestStringConvertible {
        /// The facts.
        let facts: SuccessorFacts
        /// The offer.
        let offer: SuccessorOffer
        /// The case's name in the test report.
        let testDescription: String
    }

    /// [C60]'s rows on the successor's summary, first match wins.
    static let memberCases: [GateCase] = [
        GateCase(facts: try! member(.notRead), offer: .join(link(joined: false)), testDescription: "summary unread"),
        GateCase(facts: try! member(summary(nil)), offer: .join(link(joined: false)), testDescription: "no rule"),
        GateCase(facts: try! member(summary("public", version: "12")), offer: .caption(.versionUnsupported(server)), testDescription: "version not offered"),
        GateCase(facts: try! member(summary("public", version: nil)), offer: .join(link(joined: false)), testDescription: "version unread"),
        GateCase(facts: try! member(summary("knock")), offer: .askToJoin(link(joined: false)), testDescription: "knock"),
        GateCase(facts: try! member(summary("knock", version: "6")), offer: .caption(.needsInvitation), testDescription: "knock in v6"),
        GateCase(facts: try! member(summary("knock"), versions: ["r0.6.1"]), offer: .caption(.needsInvitation), testDescription: "knock before v1.1"),
        GateCase(facts: try! member(summary("restricted", allowed: [stranger, team])), offer: .join(link(joined: false)), testDescription: "restricted, member"),
        GateCase(
            facts: try! member(summary("restricted", allowed: [stranger, named])), offer: .caption(.restricted(onlyMembersOf: named)),
            testDescription: "restricted, named"),
        GateCase(facts: try! member(summary("restricted", allowed: [stranger])), offer: .caption(.needsInvitation), testDescription: "restricted, unnamed"),
        GateCase(facts: try! member(summary("restricted", allowed: [])), offer: .join(link(joined: false)), testDescription: "restricted, list unknown"),
        GateCase(
            facts: try! member(summary("restricted", allowed: [team]), versions: ["v1.1"]), offer: .caption(.needsInvitation),
            testDescription: "restricted before v1.2"),
        GateCase(facts: try! member(summary("knock_restricted", allowed: [team])), offer: .join(link(joined: false)), testDescription: "knock_restricted, member"),
        GateCase(facts: try! member(summary("knock_restricted", allowed: [named])), offer: .askToJoin(link(joined: false)), testDescription: "knock_restricted, other"),
        GateCase(
            facts: try! member(summary("knock_restricted", allowed: [team], version: "9")), offer: .caption(.needsInvitation),
            testDescription: "knock_restricted in v9"),
        GateCase(facts: try! member(summary("invite")), offer: .caption(.needsInvitation), testDescription: "invite"),
        GateCase(facts: try! member(summary("knock", version: "org.example.v13")), offer: .caption(.needsInvitation), testDescription: "knock in a custom version"),
    ]

    /// A full account's offer follows the successor's summary.
    @Test(arguments: memberCases)
    func fullAccountOfferFollowsTheJoinConditions(_ gate: GateCase) {
        // Arrange
        let link = Self.link(joined: false)

        // Act
        let offer = SuccessorGate.offer(for: link, facts: gate.facts)

        // Assert
        #expect(offer == gate.offer)
    }

    /// No valid successor offers nothing, and a joined successor opens whatever else is known.
    @Test func noSuccessorOffersNothingAndAJoinedOneOpens() throws {
        // Arrange
        let refusing = try Self.member(Self.summary("invite"))

        // Act
        let none = SuccessorGate.offer(for: nil, facts: refusing)
        let joined = SuccessorGate.offer(for: Self.link(joined: true), facts: refusing)

        // Assert
        #expect(none == .none)
        #expect(joined == .open(Self.successor))
    }

    /// A guest's offer follows the successor's guest access: refused guests get the caption, `can_join` and an
    /// unanswered read get the join.
    @Test func guestOfferFollowsTheSuccessorsGuestAccess() {
        // Arrange
        let link = Self.link(joined: false)

        // Act
        let offers = [SuccessorGuestAccess.refusesGuests, .allowsGuests, .unknown].map { SuccessorGate.offer(for: link, facts: Self.guest($0)) }

        // Assert
        #expect(offers == [.caption(.guestsNotAllowed), .join(link), .join(link)])
    }
}
