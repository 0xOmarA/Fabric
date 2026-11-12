import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestTime
import Synchronization
import Testing

@testable import FabricUI

/// The forms a guest uses read its capabilities (ES 1.4.7): turning a room's guest access off asks a guest first, and
/// the directory's search terms ask nothing of a guest's server.
@MainActor
struct GuestFormTests {
    /// A room of the scenarios.
    nonisolated private static let room = try! RoomId("!lobby:example.org")
    /// Settings of a room that lets guests in.
    nonisolated private static let open = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .publicRoom, history: .shared, encrypted: false, guests: .allowed)
    /// The same settings keeping guests out.
    nonisolated private static let closed = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .publicRoom, history: .shared, encrypted: false, guests: .notAllowed)

    /// A guest's capabilities on a server advertising `versions`.
    private static func guest(_ versions: [String] = ["v1.19"]) -> LiveCapabilities {
        LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: versions))))
    }

    /// A guest keeping guests out is asked first ("Stop Allowing Guests?"): Cancel sends nothing and shows the settings
    /// again, confirming sends the one guest-access change. A member saves the same change without a question.
    @Test func aGuestIsAskedBeforeItStopsAllowingGuests() async {
        // Arrange
        let guestGateways = ScriptedRoomGateways()
        let memberGateways = ScriptedRoomGateways()
        let guest = RoomSettingsModel(room: Self.room, settings: Self.open, editor: guestGateways, capabilities: Self.guest(), time: ManualTimeSource().timeSource)
        let member = RoomSettingsModel(room: Self.room, settings: Self.open, editor: memberGateways, time: ManualTimeSource().timeSource)

        // Act
        guest.save(Self.closed)
        let asked = guest.state
        guest.declineGuestsOff()
        let declined = guest.state
        let sentAfterDecline = guestGateways.asked.count
        guest.save(Self.closed)
        guest.confirmGuestsOff()
        await guest.settled()
        let saved = guest.state
        member.save(Self.closed)
        await member.settled()
        let memberSaved = member.state

        // Assert
        #expect(asked == .confirmingGuestsOff(Self.closed))
        #expect(declined == .editing(Self.open))
        #expect(sentAfterDecline == 0)
        #expect(saved == .saved([RoomSettingResult(change: .guests(.notAllowed), outcome: .applied)]))
        #expect(memberSaved == .saved([RoomSettingResult(change: .guests(.notAllowed), outcome: .applied)]))
    }

    /// A guest's search terms ask the directory nothing and say they need a full account; the list without terms is
    /// asked for. A member's terms are asked for.
    @Test func aGuestsDirectoryTermsAskNothing() async {
        // Arrange
        let directory = RecordingDirectory()
        let guest = DirectoryModel(directory: directory, capabilities: Self.guest(), time: ManualTimeSource().timeSource)
        let member = DirectoryModel(directory: directory, time: ManualTimeSource().timeSource)

        // Act
        guest.search(text: "swift", server: nil)
        let refused = guest.state.notice
        let askedForTerms = directory.queries
        guest.search(text: "  ", server: nil)
        await guest.settled()
        let browsed = guest.state
        member.search(text: "swift", server: nil)
        await member.settled()
        let searched = member.state

        // Assert
        #expect(refused == .needsFullAccount(.searchDirectory))
        #expect(askedForTerms.isEmpty)
        #expect(browsed.notice == nil)
        #expect(browsed.activity == .idle)
        #expect(searched.notice == nil)
        #expect(searched.activity == .idle)
        #expect(directory.queries == [DirectoryQuery(text: "", server: nil), DirectoryQuery(text: "swift", server: nil)])
    }
}

/// A directory that records the queries it was asked and answers each with an empty page.
private final class RecordingDirectory: RoomDirectorySearching {
    /// The queries asked so far, in order, behind a lock, since the model may ask from any thread.
    private let asked = Mutex<[DirectoryQuery]>([])

    /// The queries asked, in order.
    var queries: [DirectoryQuery] {
        asked.withLock { $0 }
    }

    /// Records the query and answers an empty page.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
        asked.withLock { $0.append(query) }
        return .page(DirectoryPage(rooms: [], nextBatch: nil))
    }

    /// Never asked here.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
        .queued
    }
}
