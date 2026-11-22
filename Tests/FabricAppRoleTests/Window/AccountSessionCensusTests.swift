import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Foundation
import FabricTestTime
import Testing

/// The account session counts its own tasks in the system's census (backbone 6.4, CR-W13-70): it is built over the
/// surface's feed and takes `ModelTasks(census: surface.feed.census)`, so the draft restore with the selection write and
/// the call peer's read that showing a room starts count in `AppSystem.census` beside the models the room's view builds.
///
/// Every count is read on the main actor with no suspension in between, where only main-actor code starts or ends a
/// model task, so each difference is exact whatever the launched app does around it; the app runs on a scene clock
/// nothing advances.
@MainActor
@Suite(.scratchDirectory)
struct AccountSessionCensusTests {
    /// Showing the session's first room starts the tasks of a timeline, a standing and a typing model (the typing line's,
    /// C59) and the account's Forward… reach (DESIGN 3.8.5, made with the first timeline), as many as building those four
    /// models over the same feed starts on its own, two of the session's own (the draft restore with the selection write,
    /// and the call peer's read), the window's conversation watch, which reads the shown conversation's facts for its
    /// header and menus, its people's trust watch, which reads whom the account verified for the header's seal and the
    /// details (3.14.5), and the shown room's pinned list, whose live query gives the header's Pins tab its count
    /// (3.7.3, 3.13.7). A session whose root counted elsewhere would add only the models' tasks.
    @Test func showingARoomCountsTheSessionsOwnTasksInTheSystemCensus() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        await open.commandsSettled()
        open.session.showNoRoom()
        let session = open.session
        let surface = session.surface
        let room = open.rooms[0]
        let tasks = open.scene.system.census.counter(CensusName("tasks.modelTasks"))
        let frames = UnrunFrames()
        let beforeModels = tasks.current
        let timeline = TimelineModel(
            context: TimelineContext(
                account: surface.key, ownUser: surface.account.userId, ownDevice: surface.account.deviceId, reader: surface.readers,
                feed: surface.feed, scheduler: frames, pagination: surface.pagination, events: surface.events, retryClock: surface.time.continuous, echoes: surface.echoes,
                freshness: FreshnessBoard(), warm: WarmTimelines(),
                formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX")),
                capabilities: session.capabilities),
            room: room, thread: .main, anchor: .liveEnd)
        let standing = RoomStandingModel(
            room: room, own: surface.account.userId, capabilities: session.capabilities, reader: surface.readers, feed: surface.feed,
            scheduler: frames)
        let typing = TypingModel(source: surface.ephemeral, room: room, account: surface.account.userId, readers: surface.readers, feed: surface.feed)
        let beforeForwarding = tasks.current
        let forwarding = ForwardReachModel(own: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: frames)
        let forwardingTasks = tasks.current - beforeForwarding
        let models = tasks.current - beforeModels
        let beforeShow = tasks.current

        // Act
        session.show(room, anchor: .liveEnd, thread: .main)
        let shown = tasks.current - beforeShow
        await open.close()

        // Assert
        #expect(models > 0)
        // The window opened the newest conversation at launch (A61), so the account's Forward… reach already exists.
        #expect(forwardingTasks > 0)
        #expect(shown == models - forwardingTasks + 5)
        withExtendedLifetime(timeline) {}
        withExtendedLifetime(standing) {}
        withExtendedLifetime(typing) {}
        withExtendedLifetime(forwarding) {}
    }
}

/// A frame scheduler that never runs a frame: the models the test builds to count their tasks never read.
@MainActor
private final class UnrunFrames: FrameScheduling {
    /// No frame asked for yet.
    init() {}

    /// Drops the request: no frame comes.
    func requestFrame(for client: any FrameClient) {}
}
