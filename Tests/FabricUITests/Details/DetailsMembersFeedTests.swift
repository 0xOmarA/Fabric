import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricUI
import Testing

/// The Members tab's rows from the member list (DESIGN.md 3.13.5) through `DetailsMembersFeed.rows`, the function the
/// production feed hands the tab: the groups in 3.13.5's order, the joined ranked by role, the role words, "(you)",
/// the photos, and every group counted in full while the list is paged.
@MainActor
@Suite
struct DetailsMembersFeedTests {
    /// A first read retains the known count and uses the distinct pending and failed presentations (C-31).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func memberReadPreservesTheKnownCountAndOffersOnlyRecoverableRetry(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: true, capabilities: try Self.capabilities(users: [:]), knownJoined: 4)
        let waiting = DetailsMembersFeed.rows(of: .loading, facts: facts)
        let pending = DetailsMembersFeed.rows(of: .loading, facts: facts, showSkeleton: true)
        let failed = DetailsMembersFeed.rows(of: .failed(.busy), facts: facts)
        let fatal = DetailsMembersFeed.rows(of: .failed(.corrupt), facts: facts)
        let view = DetailsMembersView { _ in }
        let size = CGSize(width: 580, height: 400)

        // Act
        view.show(pending)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let skeleton = view.loadingRow
        view.show(failed)
        view.layoutSubtreeIfNeeded()
        let retry = view.readFailure?.retry
        view.show(fatal)

        // Assert
        #expect([waiting, pending, failed, fatal].allSatisfy { $0.count == 4 && $0.partial })
        #expect(waiting.feedback == .none && pending.feedback == .loading)
        #expect(skeleton?.shapes.count == 3 && bitmap.pixelsHigh == 800)
        #expect(retry != nil)
        #expect(view.readFailure != nil && view.readFailure?.retry == nil)
        #expect(view.loadingRow == nil)
    }

    /// A member read that failed says so in the tab's own sentence, "Fabric couldn't read this conversation's members.",
    /// with Try Again when reading again may help and without it when it cannot (C-31: the sentence a person sees, which no
    /// copy can be made to show from outside). Mistake: the notice drawn with no sentence or another tab's words.
    @Test func aFailedMemberReadSaysItsSentence() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: true, capabilities: try Self.capabilities(users: [:]), knownJoined: 4)
        let view = DetailsMembersView { _ in }
        var retried = 0
        view.onRetry = { retried += 1 }

        // Act
        view.show(DetailsMembersFeed.rows(of: .failed(.busy), facts: facts))
        view.layoutSubtreeIfNeeded()
        let transient = (view.readFailure?.sentence.stringValue, view.readFailure?.retry?.title)
        view.readFailure?.retry?.performClick(nil)
        view.show(DetailsMembersFeed.rows(of: .failed(.corrupt), facts: facts))
        view.layoutSubtreeIfNeeded()
        let lasting = (view.readFailure?.sentence.stringValue, view.readFailure?.retry)

        // Assert
        #expect(transient.0 == L10n.detailsMembersReadFailed() && transient.0?.isEmpty == false)
        #expect(transient.1 == L10n.detailsTryAgain())
        #expect(retried == 1)
        #expect(lasting.0 == L10n.detailsMembersReadFailed() && lasting.1 == nil)
    }

    /// The user.
    nonisolated static let me = try! UserId("@me:example.org")
    /// The room's creator.
    nonisolated static let alice = try! UserId("@alice:example.org")

    /// The user's capabilities in a room version 11 room created by Alice with `users` as the power levels' users.
    static func capabilities(users: [String: Int]) throws -> RoomCapabilities {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let members = users.map { #""\#($0.key)":\#($0.value)"# }.joined(separator: ",")
        let levels = try rules.powerLevels(from: try JSONDocument.parse(Array(#"{"users":{\#(members)},"invite":0,"kick":50,"ban":50}"#.utf8)).root, creators: creators)
        return RoomCapabilities(
            user: me, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: levels)), membership: .joined, encryption: .unencrypted)
    }

    /// A member list item of `name` with `membership`.
    /// `text` without the first-strong and pop isolates (U+2068, U+2069) that set names apart.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    static func item(_ name: String, _ membership: Membership, photo: String? = nil) throws -> MemberListItem {
        MemberListItem(
            id: try UserId("@\(name.lowercased()):example.org"), membership: membership, label: .named(UserText(name)),
            avatar: try photo.map { .media(try MxcUri($0)) } ?? .none)
    }

    /// A loaded page of `items` and `knocking`.
    static func output(
        _ items: [MemberListItem], knocking: [MemberListItem] = [], present: MemberCount? = nil, invited: Int? = nil, knocks: Int? = nil,
        more: PageMore = .complete
    ) -> MemberListContent {
        .loaded(
            MemberListOutput(
                items: items, knocking: knocking, diff: ListDiff(removals: [], insertions: [], moves: [], updates: []), coverage: .complete,
                present: present ?? .counted(Int64(items.count)), invited: invited ?? items.filter { $0.membership == .invite }.count,
                knocks: knocks ?? knocking.count, more: more, pendingInvites: PendingThirdPartyInvites(entries: [])))
    }

    /// Asked to Join, Joined and Invited in that order; the joined ranked creators and admins first, then moderators,
    /// then the rest, each rank in the list's order; "Admin" and "Moderator" trailing, nothing for a member; "(you)"
    /// on the user's own row; a member event's avatar as the row's photo.
    @Test func membersFeedGroupsRanksAndNamesTheRoles() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: true, capabilities: try Self.capabilities(users: ["@dan:example.org": 100, "@eve:example.org": 50]))
        let when = ServerInstant(milliseconds: 1_700_000_000_000)
        let request = MemberListItem(
            id: try UserId("@kim:example.org"), membership: .knock, label: .named(UserText("Kim")), avatar: .none,
            requestedAt: when, requestReason: UserText("I'd like to help with the release."))
        let content = Self.output(
            [
                try Self.item("Ben", .join, photo: "mxc://example.org/ben"), try Self.item("Dan", .join), try Self.item("Eve", .join),
                try Self.item("Me", .join), try Self.item("Ivy", .invite),
            ], knocking: [request])

        // Act
        let rows = DetailsMembersFeed.rows(of: content, facts: facts, requestTime: { $0 == when ? "4:25 PM" : "Unexpected time" })
        let asked = rows.groups.first { $0.kind == .askedToJoin }?.members.first
        let joined = rows.groups.first { $0.kind == .joined }?.members ?? []

        // Assert
        #expect(asked?.request?.reason == "I'd like to help with the release." && asked?.request?.time == "4:25 PM")
        #expect(rows.groups.map(\.kind) == [.askedToJoin, .joined, .invited])
        #expect(rows.groups.map { $0.members.map(\.name) } == [["Kim"], ["Dan", "Eve", "Ben", "Me"], ["Ivy"]])
        #expect(joined.map(\.role) == ["Admin", "Moderator", nil, nil])
        #expect(joined.map(\.isYou) == [false, false, false, true])
        #expect(joined.first { $0.name == "Ben" }?.photo == (try MxcUri("mxc://example.org/ben")))
        #expect(joined.first { $0.name == "Dan" }?.photo == nil)
        #expect(rows.addPeople)
        #expect(rows.count == 6)
        #expect(rows.requests == 1)
    }

    /// C-112: a request whose member event carries no display name keeps the short name every row of the app gives such a
    /// person, and says whose request it is with the full user ID beside it; a named request carries no ID.
    @Test func aRequestWithoutADisplayNameShowsItsUserID() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: true, capabilities: try Self.capabilities(users: [:]))
        let sam = try UserId("@sam:example.org")
        let unnamed = MemberListItem(id: sam, membership: .knock, label: .userId(sam), avatar: .none, requestedAt: nil, requestReason: UserText("Taking over."))
        let kim = MemberListItem(id: try UserId("@kim:example.org"), membership: .knock, label: .named(UserText("Kim")), avatar: .none, requestedAt: nil, requestReason: nil)
        let content = Self.output([try Self.item("Me", .join)], knocking: [unnamed, kim])

        // Act
        let rows = DetailsMembersFeed.rows(of: content, facts: facts, requestTime: { _ in "" })
        let asked = rows.groups.first { $0.kind == .askedToJoin }?.members ?? []

        // Assert
        #expect(asked.map(\.aside) == ["@sam:example.org", nil], "\(asked.map(\.name)) \(asked.map(\.aside))")
    }

    /// Show Devices… and the Encryption page's count (DESIGN 3.11.8): with `only` set, the tab lists just those people
    /// under the filter line, counts each group by the people it shows, offers no Add People and asks for no more pages;
    /// each row names the person's devices they have not verified where the role words would be; once everyone is
    /// listed again, the rows keep the devices for VoiceOver and show their role words.
    @Test func onlyThePeopleWithUnverifiedDevicesAreListedUnderTheFilterLine() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: true, capabilities: try Self.capabilities(users: [:]))
        let content = Self.output(
            [try Self.item("Ben", .join), try Self.item("Dan", .join), try Self.item("Me", .join), try Self.item("Ivy", .invite)],
            present: .counted(300), more: .available)
        let only: Set<UserId> = [try UserId("@ben:example.org"), try UserId("@ivy:example.org")]

        // Act
        let devices: [UserId: [String]] = [try UserId("@ben:example.org"): ["Ben's phone"], try UserId("@ivy:example.org"): ["iPad", "PHONE"]]
        let filtered = DetailsMembersFeed.rows(of: content, facts: facts, withoutKeys: { devices[$0] ?? [] }, only: only)
        let everyone = DetailsMembersFeed.rows(of: content, facts: facts, withoutKeys: { devices[$0] ?? [] })

        // Assert
        #expect(filtered.rows.first == .filterLine)
        #expect(filtered.groups.map(\.kind) == [.joined, .invited])
        #expect(filtered.groups.map { $0.members.map(\.name) } == [["Ben"], ["Ivy"]])
        #expect(filtered.groups.map(\.total) == [1, 1])
        #expect(!filtered.addPeople)
        #expect(!filtered.more)
        #expect(filtered.groups.flatMap(\.members).map { $0.role.map(Self.plain) } == ["Not verified: Ben's phone", "Not verified: iPad, PHONE"])
        #expect(!everyone.rows.contains(.filterLine))
        #expect(everyone.addPeople)
        #expect(everyone.groups.flatMap(\.members).filter(\.hasDeviceWithoutKeys).map(\.name) == ["Ben", "Ivy"])
        #expect(!everyone.groups.flatMap(\.members).contains { $0.role?.hasPrefix("Not verified") == true })
    }

    /// A list paged at its first 200 joined members of a room with 250 joined, 10 invited and 2 asking to join counts
    /// everyone (262) and heads each group with its whole count; the Invited group waits for its rows, and the content
    /// says more follow.
    @Test func membersTabCountsEveryGroupInFullWhilePaged() throws {
        // Arrange
        let facts = DetailsMemberFacts(own: Self.me, canInvite: false, capabilities: try Self.capabilities(users: [:]))
        let page = try (0..<200).map { try Self.item("M\(1_000 + $0)", .join) }
        let content = Self.output(
            page, knocking: [try Self.item("Kim", .knock), try Self.item("Lee", .knock)], present: .counted(260), invited: 10, knocks: 2,
            more: .available)

        // Act
        let rows = DetailsMembersFeed.rows(of: content, facts: facts)
        let headers: [String] = rows.rows.compactMap { row in
            guard case .header(let kind, let count) = row else {
                return nil
            }
            return "\(kind) \(count)"
        }

        // Assert
        #expect(rows.count == 262)
        #expect(rows.requests == 2)
        #expect(headers == ["askedToJoin 2", "joined 250"])
        #expect(rows.more)
        #expect(!rows.addPeople)
    }

    /// An admin and a moderator whose IDs sort after the loaded page lead the Joined group from the list's led members,
    /// admins first, though the page never reached them; the led members are those the power levels name at 50 or more
    /// and the creators, admins and creators first.
    @Test func adminsBeyondTheLoadedPageLeadTheJoinedGroup() throws {
        // Arrange
        let facts = DetailsMemberFacts(
            own: Self.me, canInvite: false, capabilities: try Self.capabilities(users: ["@zed:example.org": 100, "@yan:example.org": 50, "@bob:example.org": 0]))
        let page = try (0..<3).map { try Self.item("M\(1_000 + $0)", .join) }
        let led = [try Self.item("Zed", .join), try Self.item("Yan", .join)]
        guard case .loaded(let output) = Self.output(page, present: .counted(205), more: .available) else {
            Issue.record("no output")
            return
        }
        let content = MemberListContent.loaded(
            MemberListOutput(
                items: output.items, diff: output.diff, coverage: output.coverage, present: output.present, more: output.more, pendingInvites: output.pendingInvites,
                leading: led))

        // Act
        let rows = DetailsMembersFeed.rows(of: content, facts: facts)
        let joined = rows.groups.first { $0.kind == .joined }?.members.map(\.name) ?? []
        let privileged = DetailsMembersFeed.privileged(facts)

        // Assert
        #expect(joined == ["Zed", "Yan", "M1000", "M1001", "M1002"])
        #expect(privileged == [try UserId("@zed:example.org"), try UserId("@yan:example.org")])
    }
}
