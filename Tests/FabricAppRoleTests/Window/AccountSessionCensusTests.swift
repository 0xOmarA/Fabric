import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Foundation
import FabricTestTime
import Testing

/// The session and its models share the system task census. Both deltas are synchronous on the main actor.
@MainActor
@Suite(.scratchDirectory)
struct AccountSessionCensusTests {
    /// Start the same four models, including the immediate timeline read. Showing the room adds two session tasks
    /// (draft and call peer) and three window watches (conversation, trust and pins).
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
        let frames = NoFrames()
        let beforeModels = tasks.current
        let timeline = TimelineModel(
            context: TimelineContext(
                account: surface.key, ownUser: surface.account.userId, ownDevice: surface.account.deviceId, reader: surface.readers,
                feed: surface.feed, scheduler: frames, pagination: surface.pagination, events: surface.events, retryClock: surface.time.continuous, echoes: surface.echoes,
                freshness: FreshnessBoard(), warm: WarmTimelines(),
                formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX")),
                capabilities: session.capabilities),
            room: room, thread: .main, anchor: .liveEnd, startImmediately: true)
        let standing = RoomStandingModel(
            room: room, own: surface.account.userId, capabilities: session.capabilities, reader: surface.readers, feed: surface.feed,
            scheduler: frames)
        let typing = TypingModel(source: surface.ephemeral, room: room, account: surface.account.userId, readers: surface.readers, feed: surface.feed)
        let forwarding = ForwardReachModel(own: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: frames)
        let models = tasks.current - beforeModels
        let beforeShow = tasks.current

        // Act
        session.show(room, anchor: .liveEnd, thread: .main)
        let shown = tasks.current - beforeShow
        withExtendedLifetime((timeline, standing, typing, forwarding)) {}
        await open.close()

        // Assert
        #expect(models > 0)
        #expect(shown == models + 5)
    }
}
