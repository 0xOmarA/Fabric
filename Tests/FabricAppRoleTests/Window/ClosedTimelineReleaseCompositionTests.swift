import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Closing a conversation frees its timeline (C77, C78, ES-B13, BB 6.4; CR-W13-170): no timeline controller, timeline
/// model, media source or task of any of them outlives the window or the room it served, through the production
/// composition (`AppScene`).
///
/// The window's timeline controller owns its table, the table owns its row views, and each row view keeps the
/// configuration it shows, whose handler is the controller. A strong handler closed a cycle that kept a quit window's
/// controller alive with the last timeline it showed and that timeline's four `model` listeners. The session's media
/// sources (the timeline's image rows, its inline images, the room list's avatars) each read a subscription in a task
/// that held the source across the read, so a source that had answered a row stayed alive with that task. The scene's
/// clock counts every task of the composition, so a listener that outlives its window is a live task at the end. Each
/// wait ends at an event or fails as soon as the scene rests.
@MainActor
@Suite(.scratchDirectory)
struct ClosedTimelineReleaseCompositionTests {
    /// A window that showed a room with an avatar, an image row and a custom emote among its rows, and came to rest,
    /// frees its timeline controller, that room's timeline model and the session's three media sources once the app quit
    /// and the composition is gone, and no tracked task of the app is alive at the end.
    @Test func quittingAWindowThatShowedARoomFreesItsTimelineAndLeavesNoTaskAlive() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 5, extra: Self.pictures, state: [0: [Self.roomAvatar]])
        let scene = try #require(open).scene
        let rooms = try #require(open).rooms

        // Act
        let closed = try await Self.showRoomRestAndQuit(try #require(open))
        open = nil
        let rested = await scene.rest()
        let live = scene.time.activity.snapshot?.live

        // Assert
        #expect(closed.shownRows > 0)
        #expect(closed.shownRoom == rooms.first)
        #expect(closed.asked == MediaAsked(images: true, inlineImages: true, avatars: true))
        #expect(closed.restedBeforeQuit == .resting)
        #expect(closed.end == .quit)
        #expect(rested == .resting)
        #expect(closed.controller.isFreed)
        #expect(closed.model.isFreed)
        #expect(closed.sources.images.isFreed)
        #expect(closed.sources.inlineImages.isFreed)
        #expect(closed.sources.avatars.isFreed)
        #expect(live == 0, "\(scene.restReport)")
    }

    /// Opening another room closes the room shown: its timeline model is freed while the window stays open, and once the
    /// window rests the app runs exactly as many model tasks as it did with the first room open, so a closed room
    /// leaves no listener behind.
    @Test func openingAnotherRoomFreesTheClosedRoomsTimelineAndItsTasks() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 5)
        let tasks = open.scene.system.census.counter(CensusName("tasks.modelTasks"))
        try await open.showRoomWithRows(open.rooms[0])
        let restedOnFirst = await open.scene.rest()
        let firstRoom = open.window.timeline.model?.room
        let first = WeakObject(open.window.timeline.model)
        let tasksWithFirstOpen = tasks.current

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        let restedOnSecond = await open.scene.rest()
        let tasksWithSecondOpen = tasks.current
        let shownRoom = open.window.timeline.model?.room
        let firstFreed = first.isFreed
        await open.close()

        // Assert
        #expect(restedOnFirst == .resting)
        #expect(restedOnSecond == .resting)
        #expect(firstRoom == open.rooms[0])
        #expect(shownRoom == open.rooms[1])
        #expect(firstFreed)
        #expect(tasksWithSecondOpen == tasksWithFirstOpen)
    }

    /// The first room's avatar (`m.room.avatar`), which its room list row asks the session's avatar source for.
    static let roomAvatar = SceneState(type: "m.room.avatar", content: #"{"url":"mxc://fabric.test/room-face"}"#)

    /// An image message, whose row asks the session's image source for its thumbnail, and a message with a custom emote,
    /// whose text asks the session's inline image source for the emote, both from Alice in the first room.
    static let pictures: [SceneMessage] = {
        let room = try! RoomId("!room0:fabric.test")
        return [
            SceneMessage(
                room: room, id: "$beach:fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"beach.png","url":"mxc://fabric.test/beach","info":{"mimetype":"image/png","w":400,"h":300,"size":1234}}"#,
                timestamp: 1_700_000_090_000),
            SceneMessage(
                room: room, id: "$wave:fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"hi :cat_wave:","format":"org.matrix.custom.html","formatted_body":"hi <img data-mx-emoticon src=\"mxc://fabric.test/cat\" alt=\"cat\" title=\"cat_wave\" height=\"32\">"}"#,
                timestamp: 1_700_000_095_000),
        ]
    }()

    /// Shows the sidebar and the first room of `open` with its rows until its image row, its emote and its room list
    /// avatar were asked for, lets the window rest, reads what the test checks afterwards and quits the app. Nothing of
    /// the composition is kept past the return: the window's controller, its timeline and the session's media sources are
    /// referenced only weakly, so once the caller lets `open` go, whatever the app itself still holds stays alive and
    /// nothing else does.
    ///
    /// The sidebar is shown as View › Show Sidebar shows it: the window restores the split view's autosaved state, which
    /// another test may have left collapsed, and a collapsed list makes no row that could ask for an avatar.
    private static func showRoomRestAndQuit(_ open: OpenWindow) async throws -> ClosedWindow {
        open.window.split.splitViewItems.first?.isCollapsed = false
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let session = open.session
        await open.scene.settle { MediaAsked(window: window, session: session) == MediaAsked(images: true, inlineImages: true, avatars: true) }
        let rested = await open.scene.rest()
        let timeline = window.timeline
        let shown = ShownTimeline(rows: timeline.displayed.count, room: timeline.model?.room, asked: MediaAsked(window: window, session: session))
        let controller = WeakObject(timeline)
        let model = WeakObject(timeline.model)
        let sources = SessionMediaSources(
            images: WeakObject(session.mediaInterest), inlineImages: WeakObject(session.inlineImages), avatars: WeakObject(session.avatars))
        let end = await open.scene.quit(open.composition, run: open.run)
        return ClosedWindow(shown: shown, restedBeforeQuit: rested, end: end, controller: controller, model: model, sources: sources)
    }
}

/// Which of the session's media sources a shown room asked: its image row's thumbnail, its emote, its room list avatar.
@MainActor
private struct MediaAsked: Equatable {
    /// Whether the window's timeline registered an image row's interest.
    let images: Bool
    /// Whether the timeline's text holds an inline image's interest.
    let inlineImages: Bool
    /// Whether the room list asked for a room's avatar.
    let avatars: Bool

    /// The answers given.
    init(images: Bool, inlineImages: Bool, avatars: Bool) {
        self.images = images
        self.inlineImages = inlineImages
        self.avatars = avatars
    }

    /// What `window` and `session` asked so far.
    init(window: MainWindowController, session: AccountSession) {
        images = window.mediaInterest.statistics.subscribed > 0
        inlineImages = window.inlineImages.held > 0
        avatars = session.avatars.statistics.subscribed > 0
    }
}

/// What the timeline showed before the quit.
@MainActor
private struct ShownTimeline {
    /// The rows shown.
    let rows: Int
    /// The room shown.
    let room: RoomId?
    /// The media sources the room asked.
    let asked: MediaAsked
}

/// Weak references to the shown session's media sources.
@MainActor
private struct SessionMediaSources {
    /// The timeline's image source.
    let images: WeakObject<RepositoryMediaInterest>
    /// The timeline's inline image source.
    let inlineImages: WeakObject<RepositoryInlineImages>
    /// The room list's avatar source.
    let avatars: WeakObject<RepositoryRoomAvatars>
}

/// What a quit window left: what it showed and weak references to its timeline controller, the model it showed last and
/// the session's media sources.
@MainActor
private struct ClosedWindow {
    /// What the timeline showed before the quit.
    let shown: ShownTimeline
    /// How the rest before the quit ended.
    let restedBeforeQuit: SceneSettleEnd
    /// How the app's run ended.
    let end: AppRunEnd
    /// The window's timeline controller.
    let controller: WeakObject<TimelineViewController>
    /// The timeline model the controller showed last.
    let model: WeakObject<TimelineModel>
    /// The session's media sources.
    let sources: SessionMediaSources

    /// The rows the timeline showed before the quit.
    var shownRows: Int {
        shown.rows
    }

    /// The room the timeline showed before the quit.
    var shownRoom: RoomId? {
        shown.room
    }

    /// The media sources the room asked before the quit.
    var asked: MediaAsked {
        shown.asked
    }
}

/// A weak reference, so a test reads whether an object outlived everything the test let go of.
@MainActor
private struct WeakObject<Object: AnyObject> {
    /// The object while something else holds it.
    weak var object: Object?

    /// Whether the object is gone: a Boolean, so a failed check names the leak without describing the object.
    var isFreed: Bool {
        object == nil
    }

    /// A weak reference to `object` (none to nothing).
    init(_ object: Object?) {
        self.object = object
    }
}
