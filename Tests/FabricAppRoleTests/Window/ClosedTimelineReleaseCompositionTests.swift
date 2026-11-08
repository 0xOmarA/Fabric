import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// Closing a conversation frees its timeline (C77, ES-B13, BB 6.4; CR-W13-170): no timeline controller, timeline model
/// or task of either outlives the window or the room it served, through the production composition (`AppScene`).
///
/// The window's timeline controller owns its table, the table owns its row views, and each row view keeps the
/// configuration it shows, whose handler is the controller. A strong handler closed a cycle that kept a quit window's
/// controller alive with the last timeline it showed and that timeline's four `model` listeners. The scene's clock
/// counts every task of the composition, so a listener that outlives its window is a live task at the end. Each wait
/// ends at an event or fails as soon as the scene rests.
@MainActor
@Suite(.scratchDirectory)
struct ClosedTimelineReleaseCompositionTests {
    /// A window that showed a room's rows and came to rest frees its timeline controller and that room's timeline model
    /// once the app quit and the composition is gone, and no tracked task of the app is alive at the end.
    @Test func quittingAWindowThatShowedARoomFreesItsTimelineAndLeavesNoTaskAlive() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 5)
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
        #expect(closed.restedBeforeQuit == .resting)
        #expect(closed.end == .quit)
        #expect(rested == .resting)
        #expect(closed.controller.isFreed)
        #expect(closed.model.isFreed)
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

    /// Shows the first room of `open` with its rows, lets the window rest, reads what the test checks afterwards and quits
    /// the app. Nothing of the composition is kept past the return: the window's controller and its timeline are
    /// referenced only weakly, so once the caller lets `open` go, whatever the app itself still holds stays alive and
    /// nothing else does.
    private static func showRoomRestAndQuit(_ open: OpenWindow) async throws -> ClosedWindow {
        try await open.showRoomWithRows(open.rooms[0])
        let rested = await open.scene.rest()
        let timeline = open.window.timeline
        let shownRows = timeline.displayed.count
        let shownRoom = timeline.model?.room
        let controller = WeakObject(timeline)
        let model = WeakObject(timeline.model)
        let end = await open.scene.quit(open.composition, run: open.run)
        return ClosedWindow(shownRows: shownRows, shownRoom: shownRoom, restedBeforeQuit: rested, end: end, controller: controller, model: model)
    }
}

/// What a quit window left: what it showed and weak references to its timeline controller and the model it showed last.
@MainActor
private struct ClosedWindow {
    /// The rows the timeline showed before the quit.
    let shownRows: Int
    /// The room the timeline showed before the quit.
    let shownRoom: RoomId?
    /// How the rest before the quit ended.
    let restedBeforeQuit: SceneSettleEnd
    /// How the app's run ended.
    let end: AppRunEnd
    /// The window's timeline controller.
    let controller: WeakObject<TimelineViewController>
    /// The timeline model the controller showed last.
    let model: WeakObject<TimelineModel>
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
