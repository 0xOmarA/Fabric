import AppKit
import FabricAppRole
import FabricCore
import FabricRichText
import FabricStrings
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// A link in a message whose text shows one address while it goes to another (ES 1.7.4; the fourth audit's A4): a click,
/// the link's Open Link and VoiceOver's press each ask first in the production window, naming the real host and the
/// shown one, with Cancel the default; only Open Link opens it, through the window's stand-in opener (nothing reaches a
/// browser on this Mac). A link whose text tells the truth opens without a question; Copy Link Address copies the real
/// address, and hovering the link shows it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MismatchedLinkCompositionTests {
    /// How a test presses the link.
    enum Press: CaseIterable, CustomTestStringConvertible, Sendable {
        /// A click on the link (the text view's activation, as its mouse-up does).
        case click
        /// Open Link in the message's context menu opened on the link.
        case menu
        /// VoiceOver's press on the link's element.
        case voiceOver

        var testDescription: String {
            switch self {
            case .click: "click"
            case .menu: "Open Link"
            case .voiceOver: "VoiceOver press"
            }
        }
    }

    /// A message showing `https://yourbank.com` that goes to `https://evil.example/login`.
    static let mismatched =
        #"{"msgtype":"m.text","body":"https://yourbank.com","format":"org.matrix.custom.html","formatted_body":"Sign in at <a href='https://evil.example/login'>https://yourbank.com</a> today"}"#

    /// A message whose link text is its own address's host.
    static let truthful =
        #"{"msgtype":"m.text","body":"yourbank.com","format":"org.matrix.custom.html","formatted_body":"Sign in at <a href='https://www.yourbank.com/login'>yourbank.com</a> today"}"#

    /// Each way of pressing the link asks first, and Cancel, the answer Return gives, opens nothing.
    @Test(arguments: Press.allCases)
    func aPressOnALinkShowingAnotherAddressAsksAndCancelOpensNothing(_ press: Press) async throws {
        // Arrange
        let shown = try await Self.show(Self.mismatched)
        shown.open.scene.prompts.confirmation = .cancelled
        let openedBefore = shown.open.window.statistics.externalLinksOpened

        // Act
        try Self.press(press, on: shown)
        await shown.open.commandsSettled()
        let asked = shown.open.scene.prompts.confirmations
        let opened = shown.open.window.statistics.externalLinksOpened - openedBefore
        await shown.open.close()

        // Assert
        #expect(asked == [AppCopy.mismatchedLink(shown: "yourbank.com", real: "evil.example")])
        #expect(asked.first?.message == "This link goes to evil.example.")
        #expect(asked.first?.detail == "The text shows yourbank.com.")
        #expect(asked.first?.confirmTitle == "Open Link")
        #expect(asked.first?.defaultButton == .cancel)
        #expect(opened == 0)
    }

    /// Open Link in the question opens the real address once, through the window's opener.
    @Test(arguments: Press.allCases)
    func openLinkInTheQuestionOpensTheRealAddress(_ press: Press) async throws {
        // Arrange
        let shown = try await Self.show(Self.mismatched)
        shown.open.scene.prompts.confirmation = .confirmed
        let openedBefore = shown.open.window.statistics.externalLinksOpened

        // Act
        try Self.press(press, on: shown)
        await shown.open.commandsSettled()
        let asked = shown.open.scene.prompts.confirmations.count
        let opened = shown.open.window.statistics.externalLinksOpened - openedBefore
        await shown.open.close()

        // Assert
        #expect(asked == 1)
        #expect(opened == 1)
    }

    /// A link whose text names its own host (`www.` aside) opens on the press, with no question.
    @Test func aLinkShowingItsOwnHostOpensWithoutAsking() async throws {
        // Arrange
        let shown = try await Self.show(Self.truthful)
        let openedBefore = shown.open.window.statistics.externalLinksOpened

        // Act
        try Self.press(.click, on: shown)
        await shown.open.commandsSettled()
        let asked = shown.open.scene.prompts.confirmations
        let opened = shown.open.window.statistics.externalLinksOpened - openedBefore
        await shown.open.close()

        // Assert
        #expect(asked.isEmpty)
        #expect(opened == 1)
    }

    /// Hovering the link shows the address it goes to, and Copy Link Address copies that address, not the shown one.
    @Test func theTooltipAndCopyLinkAddressGiveTheRealAddress() async throws {
        // Arrange
        let shown = try await Self.show(Self.mismatched)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        shown.row.linkPasteboard = pasteboard
        let menu = try #require(shown.row.contextMenu(for: try Self.rightClick(on: shown)))
        let copy = try #require(menu.items.first { $0.title == L10n.actionCopyLinkAddress() })

        // Act
        let tip = shown.text.toolTip(at: shown.text.convert(shown.onLink, from: nil))
        Self.invoke(copy)
        let copied = pasteboard.string(forType: .string)
        pasteboard.releaseGlobally()
        await shown.open.close()

        // Assert
        #expect(tip == "https://evil.example/login")
        #expect(copied == "https://evil.example/login")
    }

    /// The question's sheet makes Cancel the default: Cancel in Slack's green, first as in every question (B-78), taking
    /// Return, then Open Link outlined, so a stray Return never opens the link; Open Link refuses a click that only brings
    /// Fabric forward from another app (`FirstClick.swift`).
    @Test func theQuestionsSheetMakesCancelTheDefault() {
        // Arrange
        let question = AppCopy.mismatchedLink(shown: "yourbank.com", real: "evil.example")

        // Act
        let sheet = SheetPrompts.sheet(asking: question)

        // Assert
        #expect(sheet.buttons.map(\.title) == ["Cancel", "Open Link"])
        #expect(sheet.buttons.map(\.style) == [.green, .outlined])
        #expect(sheet.cancelButton?.keyEquivalent == "\r")
        #expect(sheet.confirmButton?.keyEquivalent.isEmpty == true)
        #expect(sheet.confirmButton?.refusesFirstClick == true)
    }

    /// The window, the message's text view, its row and the link's centre in window coordinates.
    struct Shown {
        let open: OpenWindow
        let text: MessageTextView
        let row: TimelineRowView
        let target: RegionTarget
        let onLink: CGPoint
    }

    /// Opens a room holding one message of `content` and finds its link in the real layout.
    static func show(_ content: String) async throws -> Shown {
        let room = try RoomId("!room0:fabric.test")
        let message = SceneMessage(room: room, id: "$link:fabric.test", type: "m.room.message", content: content, timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message])
        try await open.showRoomWithRows(room)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let texts = FirstClickTests.views(of: MessageTextView.self, in: open.window.timeline.table)
        let text = try #require(texts.first { view in view.regionFrames.contains { FirstClickTests.isLink($0.target) } }, "the message text with the link")
        let region = try #require(text.regionFrames.first { FirstClickTests.isLink($0.target) })
        let rect = try #require(region.rects.first)
        let linkRect = text.convert(rect, to: nil)
        let row = try #require(FirstClickTests.views(of: TimelineRowView.self, in: open.window.timeline.table).first { text.isDescendant(of: $0) }, "the message's row")
        return Shown(open: open, text: text, row: row, target: region.target, onLink: CGPoint(x: linkRect.midX, y: linkRect.midY))
    }

    /// Presses the link of `shown` as `press` says.
    static func press(_ press: Press, on shown: Shown) throws {
        switch press {
        case .click:
            shown.text.activate(shown.target)
        case .menu:
            let menu = try #require(shown.row.contextMenu(for: try rightClick(on: shown)))
            let open = try #require(menu.items.first { $0.title == L10n.actionOpenLink() })
            invoke(open)
        case .voiceOver:
            let elements = shown.text.regionElements(parent: shown.row)
            let link = try #require(elements.compactMap { $0 as? TextRegionElement }.first { FirstClickTests.isLink($0.target) })
            #expect(link.accessibilityPerformPress())
        }
    }

    /// A right mouse-down on the link, made for the row's menu and never posted.
    static func rightClick(on shown: Shown) throws -> NSEvent {
        let window = try #require(shown.open.window.window)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: shown.onLink, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        return event
    }

    /// Chooses `item` as AppKit does: its action sent to its target.
    static func invoke(_ item: NSMenuItem) {
        guard let action = item.action, NSApplication.shared.sendAction(action, to: item.target, from: item) else {
            Issue.record("the menu item \(item.title) reached no target")
            return
        }
    }
}
