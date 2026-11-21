import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// What an assistive application finds for a message of the real timeline table (ES 1.8.9): AppKit answers it with its
/// own element for each row and cell and shows a cell's view inside its cell element, so every message needs a cell
/// view holding one element with the message's label, its actions once each, and its parts as children that press.
///
/// AppKit's own row and cell elements answer only the deprecated attribute calls, so a test cannot walk them without
/// unsafe code; this suite pins the structure AppKit needs, and the acceptance row K6M (`scripts/acceptance.sh --only
/// K6M`) reads and operates the same message from outside the process.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineMessageElementTests {
    /// The room.
    static let room = try! RoomId("!parts:example.org")

    /// An event at `second` seconds past the base time.
    static func event(_ id: String, from sender: UserId = ListsStore.alice, type: String = "m.room.message", content: String, at second: Int64)
        -> ListsMessage
    {
        ListsMessage(id, in: room, from: sender, type: type, content: content, at: 1_700_000_100_000 + second * 1_000)
    }

    /// The row of `event`.
    static func row(_ event: String) -> TimelineRowID {
        .item(.event(try! EventId(event)))
    }

    /// The message element in the cell view the table placed in the row of `id`, if the row is loaded.
    static func element(of id: TimelineRowID, in window: TimelineWindow) -> (cell: TimelineRowCell?, row: TimelineRowView)? {
        guard let index = window.timeline.displayed.firstIndex(where: { $0.id == id }),
            let row = window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
        else {
            return nil
        }
        return (window.timeline.table.view(atColumn: 0, row: index, makeIfNecessary: false) as? TimelineRowCell, row)
    }

    /// A message with a link and a reaction, and a thread root with one reply: the table does not answer its row views
    /// as its children (AppKit then lists its own rows to an assistive application; a table answering its row views
    /// listed none out of process); each loaded row has a cell view that is no element, holding the message's element; the element reads the row's label, lists each action once, and has the
    /// link (enabled, so a client presses it), the reaction pill and the replies bar as its children, each pointing back at
    /// it; pressing them and
    /// performing Reply in Thread reach the app, the thread only after the press or action has answered (opening it
    /// changes the window, and an answer given after that reads as failed outside the process). The link is the same element each time it is asked for: an assistive
    /// application in another process reads a child after the call that listed it returned, and an element made anew
    /// on each call is gone by then (it reads as an element with no role and no name).
    @Test func eachMessageIsOneElementWithItsPartsAsChildren() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Parts", members: [ListsStore.alice])
        try await store.sync([
            Self.event(
                "$linked",
                content: #"{"msgtype":"m.text","body":"see site link","format":"org.matrix.custom.html","formatted_body":"see <a href='https:\/\/example.org\/x'>site link</a>"}"#,
                at: 1),
            Self.event("$like", from: ListsStore.me, type: "m.reaction", content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$linked","key":"👍"}}"#, at: 2),
            Self.event("$root", content: #"{"msgtype":"m.text","body":"thread root"}"#, at: 3),
            Self.event(
                "$reply",
                content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
                at: 4),
        ])
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        let cells = window.rowViews().keys.sorted().map { window.timeline.table.view(atColumn: 0, row: $0, makeIfNecessary: false) }
        let tableAnswers = window.timeline.table.accessibilityChildren() ?? []
        let linked = try #require(Self.element(of: Self.row("$linked"), in: window))
        let root = try #require(Self.element(of: Self.row("$root"), in: window))
        let linkedElement = try #require(linked.cell?.element)
        let rootElement = try #require(root.cell?.element)

        // Act
        let label = linkedElement.accessibilityLabel()
        let actions = (linkedElement.accessibilityCustomActions() ?? []).map(\.name)
        let parts = (linkedElement.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        let link = parts.first { $0.accessibilityRole() == .link }
        let linkAskedAgain = (linkedElement.accessibilityChildren() ?? []).first { ($0 as? any NSAccessibilityProtocol)?.accessibilityRole() == .link }
        let pill = parts.first { $0.accessibilityRole() == .button && $0.accessibilityLabel()?.contains("Thumbs Up") == true }
        let rootParts = (rootElement.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
        let bar = rootParts.first { $0 is RepliesBarView }
        let linkPressed = link?.accessibilityPerformPress() ?? false
        let pillPressed = pill?.accessibilityPerformPress() ?? false
        let barPressed = bar?.accessibilityPerformPress() ?? false
        let replyInThread = rootElement.accessibilityCustomActions()?.first { $0.name == "Reply in Thread" }?.handler?() ?? false
        let actedBeforeAnswering = window.actions.performed.count + window.actions.interactions.filter { $0.interaction == .openThread }.count
        await Task.yield()
        let opened = window.actions.opened
        let interactions = window.actions.interactions
        let performed = window.actions.performed
        window.close()
        await store.release()

        // Assert
        #expect(!tableAnswers.contains { $0 is NSTableRowView }, "\(tableAnswers)")
        #expect(!cells.isEmpty && cells.allSatisfy { ($0 as? TimelineRowCell).map { !$0.isAccessibilityElement() } == true })
        #expect(linkedElement.isAccessibilityElement() && linkedElement.accessibilityRole() == .cell)
        #expect(label == linked.row.accessibilityLabel() && label?.contains("site link") == true)
        #expect(actions == (linked.row.accessibilityCustomActions() ?? []).map(\.name) && Set(actions).count == actions.count && actions.contains("Reply in Thread"))
        #expect(link?.accessibilityLabel() == "site link" && link?.isAccessibilityEnabled() == true)
        #expect(link != nil && (linkAskedAgain as AnyObject?) === (link as AnyObject?))
        #expect(parts.allSatisfy { ($0.accessibilityParent() as AnyObject?) === linkedElement })
        #expect(rootParts.allSatisfy { ($0.accessibilityParent() as AnyObject?) === rootElement })
        #expect(bar?.accessibilityLabel()?.hasPrefix("1 reply") == true)
        #expect(linkPressed && pillPressed && barPressed && replyInThread)
        #expect(actedBeforeAnswering == 0)
        #expect(opened.count == 1)
        #expect(interactions.map(\.interaction) == [.toggleReaction("👍"), .openThread])
        #expect(interactions.map(\.row) == [Self.row("$linked"), Self.row("$root")])
        #expect(performed == [PerformedAction(action: .replyInThread, row: Self.row("$root"))])
    }
    /// A received file's message offers Open first among its actions and a press, and both open it in its viewer, as a
    /// double click does, once they have answered; its message menu, as Slack's, has no Open (Save to File… stays); a text message offers no Open and no press (a press that did nothing
    /// would read as broken).
    @Test func aFilesMessageOpensFromItsActionAndItsPressAndATextHasNoPress() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Parts", members: [ListsStore.alice])
        try await store.sync([
            Self.event("$file", content: #"{"msgtype":"m.file","body":"report.txt","url":"mxc:\/\/example.org\/report","info":{"size":12}}"#, at: 1),
            Self.event("$text", content: #"{"msgtype":"m.text","body":"plain words"}"#, at: 2),
        ])
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        let fileRow = try #require(Self.element(of: Self.row("$file"), in: window))
        let file = try #require(fileRow.cell?.element)
        let text = try #require(Self.element(of: Self.row("$text"), in: window)?.cell?.element)
        let press = #selector(NSAccessibilityElement.accessibilityPerformPress)

        // Act
        let fileActions = (file.accessibilityCustomActions() ?? []).map(\.name)
        let menuTitles = (fileRow.row.messageMenu()?.items ?? []).map(\.title)
        let textActions = (text.accessibilityCustomActions() ?? []).map(\.name)
        let filePressOffered = file.isAccessibilitySelectorAllowed(press)
        let textPressOffered = text.isAccessibilitySelectorAllowed(press)
        let pressed = file.accessibilityPerformPress()
        let openedBeforeAnswering = window.actions.performed.count
        await Task.yield()
        let opened = file.accessibilityCustomActions()?.first { $0.name == "Open" }?.handler?() ?? false
        await Task.yield()
        let textPressed = text.accessibilityPerformPress()
        await Task.yield()
        let performed = window.actions.performed
        window.close()
        await store.release()

        // Assert
        #expect(fileActions.first == "Open")
        #expect(!menuTitles.isEmpty && !menuTitles.contains("Open") && menuTitles.contains("Save to File…"))
        #expect(!textActions.contains("Open"))
        #expect(filePressOffered && !textPressOffered)
        #expect(pressed && opened && !textPressed)
        #expect(openedBeforeAnswering == 0)
        #expect(performed == [PerformedAction(action: .open, row: Self.row("$file")), PerformedAction(action: .open, row: Self.row("$file"))])
    }
}
