import FabricCore
import FabricSync
@testable import FabricAppRole
import FabricUI
import Testing

/// N28L-6: with alice joined and carol only asking to join, the Members tab reads "Members 1" with its request dot, as
/// the header's "1 member, 1 asked to join" and the list's "Joined · 1" say, never "Members 2".
@MainActor
@Suite
struct DetailsMembersTabCountTests {
    /// One joined member and one request: the tab counts one member and one request.
    @Test func theTabCountsTheJoinedMembers() throws {
        // Arrange
        let alice = DetailsMember(id: try UserId("@alice:fabric.test"), name: "alice", avatar: .person("@alice:fabric.test"))
        let carol = DetailsMember(id: try UserId("@carol:fabric.test"), name: "carol", avatar: .person("@carol:fabric.test"))
        let members = DetailsMembersContent(
            addPeople: false, partial: false,
            groups: [DetailsMemberGroup(kind: .joined, members: [alice]), DetailsMemberGroup(kind: .askedToJoin, members: [carol])])
        let facts = try DetailsPlanTests.facts(power: 100)

        // Act
        let sheet = DetailsPlan.sheet(
            name: "Design Review", room: DetailsPlanTests.room, facts: facts, access: .restricted, account: DetailsPlanTests.account(),
            isGroup: false, members: members)

        // Assert
        #expect(sheet.members == DetailsMembersTab(count: 1, requests: 1))
    }
}
