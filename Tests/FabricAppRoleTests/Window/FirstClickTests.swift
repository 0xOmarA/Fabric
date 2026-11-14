import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTextLayout
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The first click from another app (batch B24): while the window is not the active one, AppKit asks the view its hit
/// test finds under a click whether it takes that click (`acceptsFirstMouse(for:)`). In the app's real windows (the main
/// window's content view is flipped), the view the window's own hit test finds at each control is that control, and it
/// answers true: the conversation header's tabs and buttons, the list header's scope name, Filter and New Message, a link
/// in message text (and not the words beside it), the profile panel's back and close, the thread card's ⋮ and close,
/// and the Settings pane list's rows. No mouse-down is sent: a real one starts AppKit's tracking loop. The buttons take
/// the first click as AppKit's buttons do, so their checks keep them so (and that each is the hit target at its middle);
/// the scope name, the link and the pane rows fail without their overrides in `FirstClick.swift`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FirstClickTests {
    /// What the window's hit test finds at the middle of `view`, and whether that view takes the first click there.
    struct Answer: CustomStringConvertible {
        let name: String
        let hitIsTheControl: Bool
        let takesFirstClick: Bool

        var description: String {
            "\(name): hit \(hitIsTheControl ? "itself" : "another view"), first click \(takesFirstClick ? "taken" : "not taken")"
        }

        var holds: Bool {
            hitIsTheControl && takesFirstClick
        }
    }

    /// The window's answer for a click at `point` (window coordinates) meant for `view`.
    static func answer(_ name: String, _ view: NSView, at point: CGPoint? = nil) -> Answer {
        let frame = view.convert(view.bounds, to: nil)
        let point = point ?? CGPoint(x: frame.midX, y: frame.midY)
        guard case .view(let hit) = view.windowHit(at: point) else {
            return Answer(name: name, hitIsTheControl: false, takesFirstClick: false)
        }
        return Answer(name: name, hitIsTheControl: hit === view, takesFirstClick: hit.acceptsFirstMouse(for: mouseDown(at: point, in: FormKit.window(of: view))))
    }

    /// A left mouse-down at `point` in `window`, built and never sent.
    static func mouseDown(at point: CGPoint, in window: NSWindow?) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
    }

    /// Every view of type `T` under `root`, in drawing order.
    static func views<T: NSView>(of type: T.Type, in root: NSView?) -> [T] {
        guard let root else {
            return []
        }
        return ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(of: type, in: $0) }
    }

    @Test func theConversationHeaderAndTheListHeaderTakeTheFirstClick() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, crowdedIn: [0])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let header = open.window.header
        let list = open.session.list.header
        let shown: [(String, NSView)] = [
            ("star", header.star), ("title", header.titleButton), ("facepile", header.facepileButton), ("call options", header.callChevron),
            ("bell", header.bell), ("find", header.find), ("more", header.more),
            ("scope name", list.scopeButton), ("Filter", list.filter), ("New Message", list.newMessage),
        ] + header.tabs.enumerated().map { ("tab \($0.offset)", $0.element) }
        let visible = shown.filter { !$0.1.isHiddenOrHasHiddenAncestor && $0.1.bounds.width > 0 }

        // Act
        let answers = visible.map { Self.answer($0.0, $0.1) }
        let flipped = window.contentView?.isFlipped
        await open.close()

        // Assert
        #expect(flipped == true, "the real window's content view is flipped")
        #expect(answers.count >= 9, "\(visible.map(\.0))")
        #expect(answers.filter { !$0.holds }.isEmpty, "\(answers)")
    }

    /// Whether a text region is a link (not a pill, a spoiler or a disclosure).
    static func isLink(_ target: RegionTarget) -> Bool {
        switch target {
        case .link:
            true
        default:
            false
        }
    }

    /// A message whose words come first and then one link.
    static let linkContent =
        #"{"msgtype":"m.text","body":"plain words first, then a link","format":"org.matrix.custom.html","formatted_body":"plain words first, then <a href='https://example.org/first-click'>a link</a>"}"#

    @Test func aLinkInMessageTextTakesTheFirstClickAndTheWordsBesideItDoNot() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let link = SceneMessage(room: room, id: "$link:fabric.test", type: "m.room.message", content: Self.linkContent, timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [link])
        try await open.showRoomWithRows(room)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let texts = Self.views(of: MessageTextView.self, in: open.window.timeline.table)
        let text = try #require(texts.first { view in view.regionFrames.contains { Self.isLink($0.target) } }, "the message text with the link")
        let rect = try #require(text.regionFrames.first { Self.isLink($0.target) }?.rects.first)
        let linkRect = text.convert(rect, to: nil)
        let onLink = CGPoint(x: linkRect.midX, y: linkRect.midY)
        let textFrame = text.convert(text.bounds, to: nil)
        let onWords = CGPoint(x: textFrame.minX + 6, y: linkRect.midY)

        // Act
        let linkAnswer = Self.answer("link", text, at: onLink)
        let wordsAnswer = Self.answer("words", text, at: onWords)
        await open.close()

        // Assert
        #expect(linkAnswer.holds, "\(linkAnswer)")
        #expect(wordsAnswer.hitIsTheControl && !wordsAnswer.takesFirstClick, "\(wordsAnswer)")
    }

    @Test func theProfilePanelsBackAndCloseTakeTheFirstClick() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { open.window.details.panel != nil }
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let panel = try #require(Self.views(of: ProfilePanelHeaderView.self, in: window.contentView).first)
        let buttons = [("close", panel.close as NSView), ("back", panel.back as NSView)].filter { !$0.1.isHiddenOrHasHiddenAncestor }

        // Act
        let answers = buttons.map { Self.answer($0.0, $0.1) }
        let takes = [panel.close, panel.back].map { $0.acceptsFirstMouse(for: nil) }
        await open.close()

        // Assert
        #expect(!answers.isEmpty && answers.filter { !$0.holds }.isEmpty, "\(answers)")
        #expect(takes == [true, true])
    }

    @Test func theThreadCardsMoreAndCloseTakeTheFirstClick() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let card = try #require(Self.views(of: ThreadCardHeader.self, in: window.contentView).first)
        let buttons = Self.views(of: KeyStopButton.self, in: card).filter { !$0.isHiddenOrHasHiddenAncestor }

        // Act
        let answers = buttons.enumerated().map { Self.answer("card button \($0.offset) (\($0.element.toolTip ?? ""))", $0.element) }
        await open.close()

        // Assert
        #expect(answers.count == 2 && answers.filter { !$0.holds }.isEmpty, "\(answers)")
    }

    @Test func theSettingsPaneListsRowsTakeTheFirstClick() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.notifications)
        await open.scene.settle { Self.views(of: SettingsPaneTable.self, in: open.window.settings?.window?.contentView).first?.numberOfRows ?? 0 > 2 }
        let settings = try #require(open.window.settings?.window)
        settings.layoutIfNeeded()
        let table = try #require(Self.views(of: SettingsPaneTable.self, in: settings.contentView).first)
        var rows: [NSTableRowView] = []
        table.enumerateAvailableRowViews { row, index in
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false), cell.accessibilityRole() != nil, row.bounds.height > 20 {
                rows.append(row)
            }
        }

        // Act
        let answers = rows.enumerated().map { Self.answer("pane row \($0.offset)", $0.element) }
        await open.close()

        // Assert
        #expect(answers.count >= 3 && answers.filter { !$0.holds }.isEmpty, "\(answers)")
    }
}

extension WindowHit {
    /// Whether the hit is `view` itself.
    func isView(_ view: NSView) -> Bool {
        if case .view(let hit) = self {
            return hit === view
        }
        return false
    }
}
