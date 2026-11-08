import FabricCore
import FabricProtocol
import Testing

@testable import FabricSync

/// The `via` servers of a link (spec appendices, "Routing"): the server of the most powerful member at 50 or above
/// first, then the most populous; unique, at most three, never an IP literal or a server the room's ACL denies.
///
/// Weaker oracle (ES 4.2): no counterpart chooses servers; the expected lists are derived from the appendix's rules.
struct PermalinkServersTests {
    /// One case of the recommendation.
    struct Case: Sendable, CustomTestStringConvertible {
        /// The rule the case shows.
        let rule: String
        /// The joined members.
        let joined: [String]
        /// The members' power levels; a member not listed has level 0.
        let levels: [String: Int64]
        /// The creators, whose power is above every level.
        let creators: [String]
        /// The servers the ACL denies (`nil`: the room has no ACL).
        let denied: [String]?
        /// The expected servers, in order.
        let expected: [String]

        /// The rule, as the argument label.
        var testDescription: String { rule }
    }

    /// The cases.
    static let cases: [Case] = [
        Case(
            rule: "a PL100 user's small server comes first, then by population",
            joined: ["@admin:a.example", "@b1:b.example", "@b2:b.example", "@b3:b.example", "@c1:c.example", "@c2:c.example"],
            levels: ["@admin:a.example": 100], creators: [], denied: nil, expected: ["a.example", "b.example", "c.example"]),
        Case(
            rule: "without a user at 50 or above, population decides",
            joined: ["@m:a.example", "@b1:b.example", "@b2:b.example", "@c1:c.example"], levels: ["@m:a.example": 49], creators: [],
            denied: nil, expected: ["b.example", "a.example", "c.example"]),
        Case(
            rule: "servers are unique and at most three",
            joined: ["@a1:a.example", "@a2:a.example", "@b:b.example", "@c:c.example", "@d1:d.example", "@d2:d.example", "@d3:d.example"],
            levels: ["@a1:a.example": 50, "@a2:a.example": 50], creators: [], denied: nil, expected: ["a.example", "d.example", "b.example"]),
        Case(
            rule: "IP literals are never chosen, with or without a port",
            joined: ["@op:10.0.0.1", "@x:10.0.0.1", "@y:[2001:db8::1]:8448", "@z:192.168.1.2:8448", "@b:b.example"],
            levels: ["@op:10.0.0.1": 100], creators: [], denied: nil, expected: ["b.example"]),
        Case(
            rule: "a server the ACL denies is never chosen, even when most populous",
            joined: ["@b1:bad.example", "@b2:bad.example", "@b3:bad.example", "@g:good.example", "@mod:bad.example"],
            levels: ["@mod:bad.example": 100], creators: [], denied: ["bad.example"], expected: ["good.example"]),
        Case(
            rule: "a two-member room gives at most two",
            joined: ["@a:a.example", "@b:b.example"], levels: [:], creators: [], denied: nil, expected: ["a.example", "b.example"]),
        Case(
            rule: "a version 12 creator's server comes first",
            joined: ["@founder:f.example", "@admin:a.example", "@a2:a.example", "@a3:a.example"], levels: ["@admin:a.example": 100],
            creators: ["@founder:f.example"], denied: nil, expected: ["f.example", "a.example"]),
        Case(
            rule: "servers are compared with their port",
            joined: ["@a:a.example", "@b:a.example:8448", "@c:a.example:8448"], levels: [:], creators: [], denied: nil,
            expected: ["a.example:8448", "a.example"]),
    ]

    /// Each case gives the servers the appendix's recommendation names.
    @Test(arguments: cases) func permalinkViaFollowsTheSpecRecommendation(_ entry: Case) throws {
        // Arrange
        let joined = try entry.joined.map { try UserId($0) }
        let creators = Set(entry.creators)
        let acl = entry.denied.map { ServerACLDisplay(allow: ["*"], deny: $0, allowsIPLiterals: true) }

        // Act
        let chosen = PermalinkServers.chosen(
            joined: joined,
            power: { user in creators.contains(user.rawValue) ? .creator : .level(entry.levels[user.rawValue] ?? 0) }, acl: acl)

        // Assert
        #expect(chosen.map(\.rawValue) == entry.expected)
    }

    /// While the room's power levels are not known, population alone ranks the servers.
    @Test func unknownPowerLevelsRankByPopulation() throws {
        // Arrange
        let joined = try ["@admin:a.example", "@b1:b.example", "@b2:b.example"].map { try UserId($0) }

        // Act
        let chosen = PermalinkServers.chosen(joined: joined, power: { _ in nil }, acl: nil)

        // Assert
        #expect(chosen.map(\.rawValue) == ["b.example", "a.example"])
    }
}
