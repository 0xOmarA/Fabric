import AppKit
import FabricCore
import FabricRichText
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// Who a timeline row keeps alive (C77, BB 6.4; CR-W13-170): a row view's configuration sends its actions to the timeline
/// controller without owning it, so the cycle controller, table, row view, configuration, controller cannot form and a
/// window's controller goes with its window.
@MainActor
@Suite(.scratchDirectory)
struct TimelineRowOwnershipTests {
    /// The room of the window test.
    static let room = try! RoomId("!owned:example.org")
    /// The message the configured row shows.
    static let message = try! EventId("$owned:example.org")
    /// The context of a live window in English.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))

    /// A row view configured to send to a handler reaches it while something else holds it, does not keep it alive once
    /// nothing else does, and then sends nothing.
    @Test func configuredRowViewDoesNotKeepItsHandlerAlive() throws {
        // Arrange
        let row = TimelineRowView()
        var handler: RecordingRowHandler? = RecordingRowHandler()
        let reference = WeakHandler(handler)
        row.configure(try Self.configuration(sendingTo: try #require(handler)))
        row.perform(.copy)
        let performedWhileHeld = handler?.performed

        // Act
        handler = nil
        row.perform(.reply)

        // Assert
        #expect(performedWhileHeld == [.copy])
        #expect(reference.handler == nil, "the row view kept its handler alive")
        #expect(row.item?.id == .item(.event(Self.message)))
    }

    /// A timeline controller whose table shows a room of thirty messages, each loaded row view configured to send to the
    /// controller, is freed with its window, and so is the timeline model it shows: nothing but the window held them.
    @Test func timelineControllerShowingRowsIsFreedWithItsWindow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Owned", members: [ListsStore.alice])
        try await store.sync(
            (0..<30).map { ListsMessage("$o\($0)", in: Self.room, body: "message \($0)", at: 1_700_000_100_000 + Int64($0) * 1_000) })

        // Act
        let shown = await Self.showAndLetGo(store)
        await store.release()

        // Assert
        #expect(shown.rowViews > 0)
        #expect(shown.configuredBeforeRelease)
        #expect(shown.controller.isFreed)
        #expect(shown.model.isFreed)
    }

    /// A message row's configuration for `handler`.
    static func configuration(sendingTo handler: any TimelineRowHandling) throws -> TimelineRowConfiguration {
        let header = EventHeader(
            event: message, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "hello"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineRowConfiguration(
            item: TimelineItem(id: .item(.event(message)), content: .message(item)), prepared: nil, textHeight: 0, image: nil, context: context,
            handler: handler)
    }

    /// Shows the room in a window of its own until its rows are on the table, reads what the test checks, and lets the
    /// window go: the controller and the model are referenced only weakly past the return.
    private static func showAndLetGo(_ store: ListsStore) async -> ShownTimeline {
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        let views = window.rowViews()
        return ShownTimeline(
            rowViews: views.count, configuredBeforeRelease: views.values.allSatisfy { $0.item != nil },
            controller: WeakObject(window.timeline), model: WeakObject(model))
    }
}

/// What a timeline window showed, and weak references to its controller and model once the window was let go.
@MainActor
private struct ShownTimeline {
    /// The row views the table had loaded.
    let rowViews: Int
    /// Whether every loaded row view showed an item.
    let configuredBeforeRelease: Bool
    /// The window's timeline controller.
    let controller: WeakObject<TimelineViewController>
    /// The timeline model it showed.
    let model: WeakObject<TimelineModel>
}

/// A weak reference, so a test reads whether an object outlived what the test let go of.
@MainActor
private struct WeakObject<Object: AnyObject> {
    /// The object while something else holds it.
    weak var object: Object?

    /// Whether the object is gone: a Boolean, so a failed check names the leak without describing the object.
    var isFreed: Bool {
        object == nil
    }

    /// A weak reference to `object`.
    init(_ object: Object) {
        self.object = object
    }
}

/// A weak reference to a recording handler.
@MainActor
private struct WeakHandler {
    /// The handler while something else holds it.
    weak var handler: RecordingRowHandler?

    /// A weak reference to `handler`.
    init(_ handler: RecordingRowHandler?) {
        self.handler = handler
    }
}

/// A row handler that records the actions it was sent.
@MainActor
private final class RecordingRowHandler: TimelineRowHandling {
    /// The actions performed, in order.
    private(set) var performed: [TimelineRowAction] = []

    /// Records `action`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        performed.append(action)
    }

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}
