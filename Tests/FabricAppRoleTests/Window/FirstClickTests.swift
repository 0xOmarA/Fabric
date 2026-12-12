import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTextLayout
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The first click from another app (batch B24): while the window is not the active one, AppKit asks the view its hit
/// test finds under a click whether it takes that click (`acceptsFirstMouse(for:)`). In the app's real windows (the main
/// window's content view is flipped), the view the window's own hit test finds at each control is that control, and it
/// answers true: the conversation header's tabs and buttons, the list header's scope name, Filter and New Message, a link
/// in message text (and not the words beside it), the profile panel's back and close, the thread card's ⋮, close and room name,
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
        let buttons: [(String, NSView)] = [("⋮", card.more), ("close", card.close)]

        // Act
        let answers = buttons.filter { !$0.1.isHiddenOrHasHiddenAncestor }.map { Self.answer($0.0, $0.1) }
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

    /// The summary of a public room the account is not in, which the room's preview offers Join for.
    static let summary =
        #"{"room_id":"!elsewhere:a.example","name":"Elsewhere","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#

    /// The link to that room.
    static let elsewhere = "https://matrix.to/#/!elsewhere:a.example?via=b.example"

    @Test func theRoomPreviewsJoinDoesNotTakeTheFirstClickAndItsCloseDoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, time: ManualTimeSource(), syncJitter: .none) { scene, account in
            scene.transport.answer(.get, "/_matrix/client/v1/room_summary/!elsewhere:a.example", status: 200, body: Self.summary)
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
        }
        await open.waitUntilOwned()
        open.window.pane.navigate(DestinationParser.resolve(Self.elsewhere, in: open.account.key))
        await open.scene.settle { RoomLinksCompositionTests.preview(in: open)?.actionButton.isHidden == false }
        let preview = try #require(RoomLinksCompositionTests.preview(in: open))
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let close = try #require(Self.views(of: FormButton.self, in: preview.view).first { $0.accessibilityLabel() == FormsCopy.close })

        // Act
        let join = Self.answer("Join (\(preview.actionButton.title))", preview.actionButton)
        let closeAnswer = Self.answer("close", close)
        await open.close()

        // Assert
        #expect(join.hitIsTheControl && !join.takesFirstClick, "\(join)")
        #expect(closeAnswer.holds, "\(closeAnswer)")
    }

    @Test func sendInTheMessageBoxAndTheThreadsReplyBoxDoesNotTakeTheFirstClickAndTheirOtherButtonsDo() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        // Empty composers have no drafts to open. Check that disabled state, then exercise every
        // enabled control, including the pencil and the live Send buttons in both composers.
        let surfaces = Self.views(of: ComposerSurfaceView.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
        let unavailable = surfaces.filter { !$0.draftsButton.isEnabled }.map { Self.answer("Empty drafts", $0.draftsButton) }
        for surface in surfaces {
            surface.composer?.textView.insertText("Unsent", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        window.layoutIfNeeded()
        let available = surfaces.count { $0.draftsButton.isEnabled }
        let sends = Self.views(of: ComposerSendButton.self, in: window.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
        let others = Self.views(of: IconButton.self, in: window.contentView).filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && ($0.shape == .composer || $0.shape.isCircle)
        }

        // Act
        let sendAnswers = sends.enumerated().map { Self.answer("Send \($0.offset)", $0.element) }
        let otherAnswers = others.enumerated().map { Self.answer("composer button \($0.offset) (\($0.element.toolTip ?? ""))", $0.element) }
        await open.close()

        // Assert
        #expect(unavailable.count == 2 && unavailable.allSatisfy { $0.hitIsTheControl && !$0.takesFirstClick })
        #expect(available == 2)
        #expect(sendAnswers.count == 2 && sendAnswers.filter { !($0.hitIsTheControl && !$0.takesFirstClick) }.isEmpty, "\(sendAnswers)")
        #expect(otherAnswers.count >= 2 && otherAnswers.filter { !$0.holds }.isEmpty, "\(otherAnswers)")
    }

    @Test func saveInAnEditedMessagesEditorDoesNotTakeTheFirstClickAndItsCancelDoes() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        let row = try #require(bench.window.timeline.displayed.first { TimelineActionsTests.isOwnMessage($0) })
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(bench.window.timeline.inlineEditor)
        let window = try #require(bench.window.window)
        bench.window.timeline.table.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        // Act
        let save = Self.answer("Save", editor.saveButton)
        let cancel = Self.answer("Cancel", editor.cancelButton)
        await bench.close()

        // Assert
        #expect(save.hitIsTheControl && !save.takesFirstClick, "\(save)")
        #expect(cancel.holds, "\(cancel)")
    }

    @Test func theInvitationBarsButtonsDoNotTakeTheFirstClickButGoToNewRoomDoes() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 868, height: 64), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let bar = RoomStandingBar(actions: RoomStandingActions(accept: { _ in }, decline: {}))
        window.contentView = bar
        let place = { (buttons: Set<StandingBarButton>) in
            bar.show(StandingBarContent(line: AppCopy.invitedLine, buttons: buttons))
            bar.frame = CGRect(x: 0, y: 0, width: 868, height: bar.barHeight(forWidth: 868))
            bar.layoutSubtreeIfNeeded()
        }

        // Act
        place([.accept, .decline, .block])
        let invitation = [Self.answer("Accept", bar.acceptButton), Self.answer("Decline", bar.declineButton), Self.answer("Block…", bar.blockButton)]
        place([.askAgain])
        let askAgain = Self.answer("Ask Again", bar.askAgainButton)
        place([.joinNewRoom])
        let joinNew = Self.answer("Join New Room", bar.joinNewRoomButton)
        place([.goToNewRoom])
        let goTo = Self.answer("Go To New Room", bar.goToNewRoomButton)
        window.close()

        // Assert
        let refusing = invitation + [askAgain, joinNew]
        #expect(refusing.filter { !($0.hitIsTheControl && !$0.takesFirstClick) }.isEmpty, "\(refusing)")
        #expect(goTo.holds, "\(goTo)")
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
