import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Aliases and the public room directory against tuwunel (`directory.yaml`, `list_public_rooms.yaml`): Fabric's
/// intents write them and Fabric's reader reads them back, and the server's own answers are the judge.
@Suite(.scratchDirectory)
struct AliasAndDirectoryTests {
    /// An alias is published and resolves to its room with the server that holds it, is listed among the room's
    /// local aliases, publishing it again is done without a second claim, another room claiming it is refused
    /// (tuwunel answers 409 `M_UNKNOWN`, not the specification's `M_ROOM_IN_USE`, and the intent keeps the code the
    /// server gave), and removing it leaves nothing to resolve. The alias is the tenant's own name, which no other test
    /// on the shared server claims.
    @Test(.engineGate(.shared), .timeLimit(.minutes(4)))
    func directoryBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let room = try await fixture.createRoom(name: "Plans")
            let other = try await fixture.createRoom(name: "Other")
            let alias = try RoomAlias("#\(fixture.net.server.name("plans")):\(fixture.net.server.serverName)")
            let reader = DirectoryReader(device: owner.own, sender: fixture.net.coordinator)
            let unknown = try ErrorCode("M_UNKNOWN")

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                let published = try await owner.settled(try await owner.submit(RoomAdminCommand(.publishAlias(alias, room: room)), lane: .independent), "publish")
                let resolved = try await reader.resolve(alias)
                let aliases = try await reader.localAliases(of: room)
                let again = try await owner.settled(try await owner.submit(RoomAdminCommand(.publishAlias(alias, room: room)), lane: .independent), "publish again")
                let clashing = try await owner.submit(RoomAdminCommand(.publishAlias(alias, room: other)), lane: .independent)
                let clashed = try await owner.settled(clashing, "clash")
                let clash = try await owner.terminalReason(of: clashing)
                let removed = try await owner.settled(try await owner.submit(RoomAdminCommand(.removeAlias(alias, room: room)), lane: .independent), "remove")
                let afterRemoval = await Self.failure { () async throws(NetworkFailure) in _ = try await reader.resolve(alias) }
                return AliasOutcome(
                    published: published, resolved: resolved, aliases: aliases, again: again, clashed: clashed, clash: clash, removed: removed,
                    afterRemoval: afterRemoval)
            }
            await owner.release()

            // Assert
            #expect(outcome.published == .succeeded)
            #expect(outcome.resolved.room == room)
            #expect(outcome.resolved.servers == [try ServerName(fixture.net.server.serverName)])
            #expect(outcome.aliases == [alias])
            #expect(outcome.again == .succeeded)
            #expect(outcome.clashed == .failed)
            #expect(outcome.clash == .some(.known(.rejected(unknown))))
            #expect(outcome.removed == .succeeded)
            #expect(outcome.afterRemoval == .rejected(.notFound, status: 404))
        }
    }

    /// A room listed in the directory shows up in a filtered listing, in pages that continue by token, and leaves it
    /// when it is unlisted; the room's own visibility reads back as set. The listing is the shared server's, so every
    /// query filters by the tenant's own name for "Haystack", which the listed rooms' names carry and no other test's
    /// do: the pages hold this test's rooms and nothing else.
    @Test(.engineGate(.shared), .timeLimit(.minutes(4)))
    func listPublicRoomsBehavesAgainstTuwunel() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let owner = try await AdminOwner.acquire(fixture, setup: SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain")))
            let haystack = fixture.net.server.name("Haystack")
            let first = try await fixture.createRoom(name: "Needle \(haystack) One")
            let second = try await fixture.createRoom(name: "Needle \(haystack) Two")
            let hidden = try await fixture.createRoom(name: fixture.net.server.name("Hidden"))
            let reader = DirectoryReader(device: owner.own, sender: fixture.net.coordinator)

            // Act
            let outcome = try await owner.running(sync: .off) { _ in
                for room in [first, second] {
                    _ = try await owner.settled(try await owner.submit(RoomAdminCommand(.setDirectoryVisibility(room, .listed)), lane: .independent), "list")
                }
                let visibility = try await reader.visibility(of: first)
                let hiddenVisibility = try await reader.visibility(of: hidden)
                let page = try await reader.publicRooms(PublicRoomsQuery(search: haystack, server: nil, limit: 1, since: nil))
                let next = try await reader.publicRooms(PublicRoomsQuery(search: haystack, server: nil, limit: 1, since: page.next))
                let found = try await reader.publicRooms(PublicRoomsQuery(search: haystack, server: nil, limit: 10, since: nil))
                let none = try await reader.publicRooms(
                    PublicRoomsQuery(search: fixture.net.server.name("Hidden"), server: nil, limit: 10, since: nil))
                _ = try await owner.settled(try await owner.submit(RoomAdminCommand(.setDirectoryVisibility(first, .unlisted)), lane: .independent), "unlist")
                let afterUnlisting = try await reader.publicRooms(PublicRoomsQuery(search: haystack, server: nil, limit: 10, since: nil))
                return DirectoryOutcome(
                    visibility: visibility, hiddenVisibility: hiddenVisibility, firstPage: page, secondPage: next, searched: found, hiddenSearch: none,
                    afterUnlisting: afterUnlisting)
            }
            await owner.release()

            // Assert
            #expect(outcome.visibility == .listed)
            #expect(outcome.hiddenVisibility == .unlisted)
            #expect(outcome.firstPage.rooms.count == 1)
            #expect(outcome.firstPage.next != nil)
            #expect(Set(outcome.firstPage.rooms.map(\.id) + outcome.secondPage.rooms.map(\.id)) == [first, second])
            #expect(Set(outcome.searched.rooms.map(\.id)) == [first, second])
            #expect(Set(outcome.searched.rooms.compactMap { $0.name?.revealForDisplay() }) == ["Needle \(haystack) One", "Needle \(haystack) Two"])
            #expect(outcome.hiddenSearch.rooms.isEmpty)
            #expect(outcome.afterUnlisting.rooms.map(\.id) == [second])
        }
    }
}

/// What the alias test saw.
private struct AliasOutcome: Sendable {
    /// How publishing ended.
    let published: IntentSettlement
    /// What the alias resolved to.
    let resolved: ResolvedAlias
    /// The room's local aliases.
    let aliases: [RoomAlias]
    /// How publishing it again ended.
    let again: IntentSettlement
    /// How another room's claim ended.
    let clashed: IntentSettlement
    /// Why the claim failed.
    let clash: ReasonColumn<TerminalReason>?
    /// How removing it ended.
    let removed: IntentSettlement
    /// What resolving it after removal answered.
    let afterRemoval: NetworkFailure?
}

/// What the directory test saw.
private struct DirectoryOutcome: Sendable {
    /// The first room's visibility.
    let visibility: DirectoryVisibility
    /// The unlisted room's visibility.
    let hiddenVisibility: DirectoryVisibility
    /// The first page of one room.
    let firstPage: PublicRoomsPage
    /// The page after it.
    let secondPage: PublicRoomsPage
    /// The filtered search for the shared word.
    let searched: PublicRoomsPage
    /// The filtered search for the unlisted room.
    let hiddenSearch: PublicRoomsPage
    /// The listing after the first room was unlisted.
    let afterUnlisting: PublicRoomsPage
}

/// Failures of the readers.
extension AliasAndDirectoryTests {
    /// The failure `operation` ends with, `nil` when it succeeds.
    static func failure(_ operation: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }
}
