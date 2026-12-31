import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's report (2026-11-13): "You click on the Composer, it doesn't activate. You try typing, nothing works", and
/// the typing then jumped to another conversation. In the app's real main window (its content view is flipped, which a
/// test window's never is), a click anywhere in the message box gives the box's text view the keyboard: on the
/// placeholder, on the text, in the padding round it, in the empty part of the tool row, with nothing holding the
/// keyboard before; in a fresh room, with a draft,
/// after switching rooms, after the window lost and regained key, with a reply banner, in a thread's box. Every click is
/// also a first click: the test window is never key, so each goes on only because the view it lands on takes the first
/// mouse, as the click from another app does. And letters typed while the list or the timeline has the keyboard go into
/// the box, never choosing a conversation by name.
///
/// The click goes by AppKit's own steps, as `NSWindow.sendEvent` takes them, without an event loop (a test process has
/// none, and a mouse-down in a window that is not key would make AppKit activate it, which a test on a Mac someone works
/// at must never do): the window's own hit test picks the view; in a window that is not key the click goes on only when
/// that view `acceptsFirstMouse`; the view becomes the first responder when it `acceptsFirstResponder`; the box's own
/// surface then gets the mouse-down. What a real mouse adds is the text view's tracking loop, which places the caret.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ComposerFocusRealWindowTests {
    /// The window and controller of a launched app with one room open (and a second one known), the focus in the
    /// timeline, as when the person was reading.
    struct Open {
        let scene: AppScene
        let composition: AppComposition
        let run: Task<AppRunEnd, Never>
        let controller: MainWindowController
        let window: NSWindow
        let session: AccountSession
        let rooms: [RoomId]

        /// Quits the app.
        func close() async {
            _ = await scene.quit(composition, run: run)
        }
    }

    /// Launches over two rooms ("!one:fabric.test" with `messages`, "!two:fabric.test" with one), opens the first,
    /// and puts the focus in the timeline.
    static func launch(messages: [String] = ["hello", "second", "third"]) async throws -> Open {
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s0", room: "!one:fabric.test", messages: messages, joining: true)))
        await scene.settle { scene.syncParked(from: "s0") }
        #expect(scene.answerSync(from: "s0", with: try AppScene.syncResponse(next: "s1", room: "!two:fabric.test", messages: ["other"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") }
        let controller = try #require(composition.window)
        let session = try #require(controller.session)
        let rooms = [try RoomId("!one:fabric.test"), try RoomId("!two:fabric.test")]
        await scene.settled { session.open(rooms[0], origin: .keyboard) }
        await scene.settle { controller.timeline.displayed.count >= 3 }
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        window.makeFirstResponder(controller.timeline.table)
        return Open(scene: scene, composition: composition, run: run, controller: controller, window: window, session: session, rooms: rooms)
    }

    /// Where a person clicks in `surface`'s box, in window coordinates: the placeholder (while the box is empty), the
    /// padding 4 pt inside the box's leading edge, and the empty part of the tool row between the last tool and Send.
    static func places(in surface: ComposerSurfaceView) -> [(String, CGPoint)] {
        let glass = surface.glass.convert(surface.glass.bounds, to: nil)
        let lastTool = surface.formattingButton
        let tool = lastTool.convert(lastTool.bounds, to: nil)
        let send = surface.sendButton.convert(surface.sendButton.bounds, to: nil)
        var places = [("padding", CGPoint(x: glass.minX + 4, y: glass.midY)), ("tool row", CGPoint(x: (tool.maxX + send.minX) / 2, y: send.midY))]
        if !surface.placeholderField.isHidden {
            let placeholder = surface.placeholderField.convert(surface.placeholderField.bounds, to: nil)
            places.insert(("placeholder", CGPoint(x: placeholder.minX + 30, y: placeholder.midY)), at: 0)
        }
        return places
    }

    /// Clicks at `point` (window coordinates) by AppKit's steps (see the suite); returns the class of the view the click
    /// went to, or "swallowed" when the window kept it.
    static func click(_ window: NSWindow, at point: CGPoint) throws -> String {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        // The content view's superview, the frame view, lies at the window's origin unflipped: a window point is a point
        // of it, which is what the content view's `hitTest` takes, flipped or not (`windowHit(at:)`).
        let content = try #require(window.contentView)
        guard let hit = content.hitTest(point) else {
            return "nothing"
        }
        guard window.isKeyWindow || hit.acceptsFirstMouse(for: down) else {
            return "swallowed by \(type(of: hit))"
        }
        if hit.acceptsFirstResponder, window.firstResponder !== hit {
            window.makeFirstResponder(hit)
        }
        if hit is ComposerBoxContentView {
            hit.mouseDown(with: down)
        }
        // Another view's own mouse-down is not played: a label passes it to the text view's mouse-down, whose tracking
        // loop needs an event loop and never makes the text view the first responder; the focus is decided by now.
        return String(describing: type(of: hit))
    }

    /// Clicks each place of `surface`'s box with the focus in the timeline first; returns, per place, where the click
    /// went and whether the box's text view had the keyboard afterwards.
    static func clickEverywhere(in surface: ComposerSurfaceView, of composer: ComposerController, open: Open) throws -> [String] {
        try places(in: surface).map { name, point in
            let before = Self.unfocus(open.window, from: composer)
            let hit = try click(open.window, at: point)
            let focused = open.window.firstResponder === composer.textView
            return "\(name): \(hit) \(before ? "" : "(the box had the keyboard before) ")\(focused ? "focused" : "NOT focused")"
        }
    }

    /// Takes the keyboard from everything (the window itself becomes the first responder, as when nothing has it);
    /// returns whether the box no longer had it.
    @discardableResult
    static func unfocus(_ window: NSWindow, from composer: ComposerController) -> Bool {
        window.makeFirstResponder(nil)
        return window.firstResponder !== composer.textView
    }

    /// Whether every result says the box's text view did not have the keyboard before the click and had it after.
    static func allFocused(_ results: [String]) -> Bool {
        print("composer clicks: \(results)")
        return !results.isEmpty && results.allSatisfy { $0.hasSuffix(" focused") && !$0.contains("had the keyboard before") && !$0.contains("NOT") }
    }

    /// A fresh room: the placeholder, the padding and the tool row's empty part each give the box the keyboard.
    @Test func clickAnywhereInAFreshRoomsBoxGivesItTheKeyboard() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)

        let results = try Self.clickEverywhere(in: open.controller.pane.composerSurface, of: composer, open: open)
        let flipped = open.window.contentView?.isFlipped
        await open.close()

        #expect(flipped == true)
        #expect(results.count == 3)
        #expect(Self.allFocused(results), "\(results)")
    }

    /// With a draft, a click on its text gives the box the keyboard, and so do the padding and the tool row.
    @Test func clickOnADraftGivesTheBoxTheKeyboard() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        let surface = open.controller.pane.composerSurface
        open.window.makeFirstResponder(composer.textView)
        composer.textView.insertText("hello there", replacementRange: NSRange(location: NSNotFound, length: 0))
        open.window.layoutIfNeeded()
        composer.textView.setSelectedRange(NSRange(location: 3, length: 0))
        let caret = try #require(composer.textView.caretRect())
        let onText = composer.textView.convert(CGPoint(x: caret.midX, y: caret.midY), to: nil)

        let unfocused = Self.unfocus(open.window, from: composer)
        let hit = try Self.click(open.window, at: onText)
        let textFocused = open.window.firstResponder === composer.textView
        let results = try Self.clickEverywhere(in: surface, of: composer, open: open)
        await open.close()

        #expect(unfocused)
        #expect(hit == "ComposerTextView")
        #expect(textFocused)
        #expect(Self.allFocused(results), "\(results)")
    }

    @Test(arguments: [false, true])
    func theDraftAboveTheCaretIsOneKeyboardStopAway(continuing: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room0:fabric.test"]}"#, in: account.key)
        }
        let window = try #require(open.window.window as? ShellWindow)
        window.keyboardNavigation = { true }
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(open.window.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("The last train.", replacementRange: writer.textView.selectedRange())
        writer.textView.setSelectedRange(NSRange(location: 4, length: 4))
        try await open.showRoomWithRows(open.rooms[1])
        open.session.openFromConversationList(open.rooms[0], origin: .pointer)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && open.window.pane.composer?.draftRestored == true && window.returningComposer == nil }
        window.layoutIfNeeded()
        let text = try #require(open.window.pane.composer?.textView)
        let surface = open.window.pane.composerSurface
        let preview = surface.noticeRow.sentence
        let resting = preview.convert(preview.bounds, to: nil)
        let messageBox = surface.glass.convert(surface.glass.bounds, to: nil)
        #expect(resting.minY >= messageBox.maxY)
        if continuing {
            text.insertText("At six.", replacementRange: text.selectedRange())
            window.layoutIfNeeded()
            #expect(preview.convert(preview.bounds, to: nil) == resting)
            #expect(surface.glass.convert(surface.glass.bounds, to: nil) == messageBox)
        }
        #expect(surface.draftRetry.frame.minX < preview.frame.minX)
        let point = preview.convert(CGPoint(x: 24, y: preview.bounds.midY), to: nil)
        #expect((window.contentView?.hitTest(point) === surface.draftRetry) == !continuing)
        window.sendEvent(try #require(WindowFocusOrderTests.tab(backward: true, in: window)))
        try #require(window.firstResponder === surface.draftRetry)
        window.sendEvent(try Self.key("\r", window, code: 36))
        #expect(window.firstResponder === text)
        #expect(text.string == (continuing ? "The last train.\nAt six." : "The last train."))
        if !continuing { #expect(text.selectedRange() == NSRange(location: 4, length: 4)) }
        await open.close()
    }

    /// After switching to another room, a click in the new room's box gives that box the keyboard.
    @Test func clickAfterSwitchingRoomsGivesTheNewBoxTheKeyboard() async throws {
        let open = try await Self.launch()
        await open.scene.settled { open.session.open(open.rooms[1], origin: .pointer) }
        await open.scene.settle { open.controller.pane.composer?.model.room == open.rooms[1] && !open.controller.paneCurtainShows }
        open.window.layoutIfNeeded()
        let composer = try #require(open.controller.pane.composer)

        let results = try Self.clickEverywhere(in: open.controller.pane.composerSurface, of: composer, open: open)
        await open.close()

        #expect(composer.model.room == open.rooms[1])
        #expect(Self.allFocused(results), "\(results)")
    }

    /// Launch and history can show a room without asking for keyboard focus. Typing later from
    /// its transcript must still target the restored selection in that room.
    @Test func aRestoredRoomAcceptsTypingFromTheTimeline() async throws {
        let open = try await Self.launch()
        let old = try #require(open.controller.pane.composer)
        await open.scene.settled {
            open.session.show(open.rooms[1], anchor: .liveEnd, thread: .main)
        }
        let composer = try #require(open.controller.pane.composer)
        await open.scene.settle { composer.draftRestored }
        let view = composer.textView
        view.insertText("Send schedule", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.setSelectedRange(NSRange(location: 5, length: 8))
        try #require(open.window.makeFirstResponder(open.controller.timeline.table))
        for character in "plan" {
            open.window.sendEvent(try Self.key(String(character), open.window))
        }
        let focused = open.window.firstResponder === view
        let result = view.string
        let previous = old.textView.string
        await open.close()
        #expect(focused && result == "Send plan")
        #expect(previous.isEmpty)
    }

    /// A click on another conversation's row gives its composer the keyboard before its messages arrive.
    @Test func openingAnotherRoomByPointerFromTheBoxLeavesTheKeyboardInTheNewBox() async throws {
        let open = try await Self.launch()
        let before = try #require(open.controller.pane.composer)
        let typing = open.window.makeFirstResponder(before.textView)

        open.session.open(open.rooms[1], origin: .pointer)
        let newBox = try #require(open.controller.pane.composer)
        #expect(!open.controller.paneCurtainShows)
        #expect(open.window.firstResponder === newBox.textView)
        await open.scene.settle { open.controller.pane.composer?.model.room == open.rooms[1] && !open.controller.paneCurtainShows }
        let after = open.controller.pane.composer
        let responder = open.window.firstResponder.map { String(describing: type(of: $0)) } ?? "nothing"
        let inNewBox = after.map { open.window.firstResponder === $0.textView } ?? false
        await open.close()

        #expect(typing)
        #expect(after !== before)
        #expect(inNewBox, "after the switch the keyboard is on \(responder)")
    }

    /// After the window lost key and got it back, a click in the box gives it the keyboard.
    @Test func clickAfterTheWindowCameBackGivesTheBoxTheKeyboard() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        open.window.resignKey()
        open.window.becomeKey()

        let results = try Self.clickEverywhere(in: open.controller.pane.composerSurface, of: composer, open: open)
        await open.close()

        #expect(Self.allFocused(results), "\(results)")
    }

    /// With the reply banner showing, a click on the box's placeholder ("Reply…"), padding or tool row gives it the keyboard.
    @Test func clickWithAReplyBannerGivesTheBoxTheKeyboard() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        #expect(composer.beginReply(to: try EventId("$second"), thread: .main))
        open.window.layoutIfNeeded()
        let surface = open.controller.pane.composerSurface

        let banner = !surface.replyRow.isHidden
        let results = try Self.clickEverywhere(in: surface, of: composer, open: open)
        await open.close()

        #expect(banner)
        #expect(results.count == 3)
        #expect(Self.allFocused(results), "\(results)")
    }

    /// In a thread's box, beside the conversation, a click gives the thread's box the keyboard.
    @Test func clickInAThreadsBoxGivesItTheKeyboard() async throws {
        let open = try await Self.launch()
        let key = try #require(open.controller.timeline.model?.key)
        open.controller.openThread(try EventId("$hello"), in: key)
        await open.scene.settle { open.controller.threadCard.composer != nil && open.controller.split.isRightCardShown }
        open.window.layoutIfNeeded()
        let composer = try #require(open.controller.threadCard.composer)

        let results = try Self.clickEverywhere(in: open.controller.threadCard.composerSurface, of: composer, open: open)
        await open.close()

        #expect(Self.allFocused(results), "\(results)")
    }

    /// The click that brings Fabric to the front from another app: the window is not key and nothing has the keyboard;
    /// the first click lands on the box's placeholder; then the window becomes key and the app active, as AppKit does
    /// after that click (`becomeKey()` and the window's and the application's notifications, so every observer that could
    /// put an earlier focus back runs). The box's text view still has the keyboard, and a key the window then gets lands
    /// in it.
    @Test func becomingKeyAfterTheFirstClickKeepsTheKeyboardInTheBox() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        let shell = try #require(open.window as? ShellWindow)
        let placeholder = try #require(Self.places(in: open.controller.pane.composerSurface).first { $0.0 == "placeholder" })
        let notKey = !shell.isKeyWindow
        let unfocused = Self.unfocus(shell, from: composer)

        let hit = try Self.click(shell, at: placeholder.1)
        let afterClick = shell.firstResponder === composer.textView
        shell.becomeKey()
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: shell)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: shell)
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApplication.shared)
        await open.scene.settle { true }
        let afterKey = shell.firstResponder === composer.textView
        shell.sendEvent(try Self.key("x", shell))
        let typed = composer.textView.string
        await open.close()

        #expect(notKey && unfocused)
        #expect(hit == "ComposerTextView")
        #expect(afterClick)
        #expect(afterKey)
        #expect(typed == "x")
    }

    /// The message box's right-click menu in the real window (DESIGN.md C55), read by `menu(for:)` and never popped: a
    /// palette row of Bold, Italic, Underline and Strikethrough first, each acting on the selection, and no Text Effects
    /// anywhere; the rest is the text view's own menu (Cut, Copy, Paste and the system's submenus).
    @Test func rightClickMenuHasTheFormatPaletteFirstAndNoTextEffects() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        let view = composer.textView
        open.window.makeFirstResponder(view)
        view.insertText("word", replacementRange: NSRange(location: NSNotFound, length: 0))
        view.setSelectedRange(NSRange(location: 0, length: 4))
        let caret = try #require(view.caretRect())
        let point = view.convert(CGPoint(x: caret.midX, y: caret.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: open.window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))

        let menu = try #require(view.menu(for: click))
        let first = menu.items.first
        let palette = first?.submenu
        let titles = menu.items.map(\.title)
        print("composer menu: \(titles)")
        let everyTitle = titles + menu.items.compactMap(\.submenu).flatMap { $0.items.map(\.title) }
        if let bold = palette?.items.first, let action = bold.action {
            NSApplication.shared.sendAction(action, to: bold.target, from: bold)
        }
        let bolded = view.formatsCoveringSelection()
        await open.close()

        #expect(first?.identifier == ComposerTextView.formatPaletteIdentifier)
        #expect(palette?.presentationStyle == .palette)
        #expect(palette?.items.map(\.title) == ["Bold", "Italic", "Underline", "Strikethrough"])
        #expect(palette?.items.allSatisfy { ($0.target as AnyObject?) === view } == true)
        #expect(menu.items.dropFirst().first?.isSeparatorItem == true)
        #expect(!everyTitle.contains { $0.localizedCaseInsensitiveContains("Text Effects") })
        #expect(menu.items.contains { $0.action == #selector(NSText.copy(_:)) })
        #expect(bolded.contains(.bold))
    }

    /// A key-down of `character`, as the keyboard sends it.
    static func key(_ character: String, _ window: NSWindow, modifiers: NSEvent.ModifierFlags = [], code: UInt16 = 4) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code))
    }

    /// C-412: paging through messages leaves the draft, its caret and keyboard focus in the message field.
    @Test func pageKeysInTheComposerScrollMessagesAndKeepTheCaret() async throws {
        let open = try await Self.launch(messages: (1...80).map { "Message \($0)" })
        let text = try #require(open.controller.pane.composer?.textView)
        let timeline = open.controller.timeline
        let clip = timeline.scrollView.contentView
        let pageUp = try Self.key("\u{F72C}", open.window, modifiers: .function, code: 116)
        let pageDown = try Self.key("\u{F72D}", open.window, modifiers: .function, code: 121)
        let caret = NSRange(location: 3, length: 0)
        open.window.becomeKey()
        open.window.makeFirstResponder(text)
        text.insertText("kept draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        text.setSelectedRange(caret)
        open.window.layoutIfNeeded()
        let height = clip.bounds.height
        clip.scroll(to: NSPoint(x: 0, y: max(timeline.table.bounds.height - height, 0)))
        let bottom = clip.bounds.minY

        open.window.sendEvent(pageUp)
        let up = clip.bounds.minY
        let keptCaretOnPageUp = open.window.firstResponder === text && text.selectedRange() == caret
        open.window.sendEvent(pageDown)
        let down = clip.bounds.minY
        let keptDraftAndCaret = open.window.firstResponder === text && text.selectedRange() == caret && text.string == "kept draft"
        await open.close()

        #expect(height > 0 && bottom >= height)
        let overlap = height - (bottom - up)
        #expect(overlap >= timeline.stickyDate.metrics.dividerHeight + 2 * 20)
        #expect(overlap <= height / 3 + 1)
        #expect(abs(down - bottom) <= 1)
        #expect(keptCaretOnPageUp && keptDraftAndCaret)
    }

    @Test(arguments: [false, true])
    func tabAfterTheQuestionStartsTheFirstAnswer(fullKeyboardNavigation: Bool) async throws {
        let open = try await Self.launch()
        let window = try #require(open.window as? ShellWindow)
        window.keyboardNavigation = { fullKeyboardNavigation }
        window.becomeKey()
        let writer = try #require(open.controller.pane.composer)
        writer.beginPoll()
        writer.textView.insertText("Which bus?", replacementRange: writer.textView.selectedRange())
        for letter in ["a", "b"] {
            window.sendEvent(try Self.key("\t", window, code: 48))
            window.sendEvent(try Self.key(letter, window, code: letter == "a" ? 0 : 11))
        }
        let question = writer.textView.string
        let choices = writer.pollDraft?.choices
        await open.close()
        #expect(question == "Which bus?")
        #expect(choices == ["a", "b", ""])
    }

    /// B-100: the third choice keeps its geometry and focus as the next field appears, and Tab reveals it when clipped.
    @Test(arguments: [700.0, 480.0], [false, true])
    func addingAPollChoiceKeepsTheActiveFieldAndTranscriptSteady(height: Double, settleBeforeTab: Bool) async throws {
        let open = try await Self.launch()
        let window = try #require(open.window as? ShellWindow)
        let composer = try #require(open.controller.pane.composer)
        let poll = open.controller.pane.composerSurface.pollRow
        window.keyboardNavigation = { false }
        window.setContentSize(CGSize(width: 1_000, height: CGFloat(height)))
        window.becomeKey()
        composer.beginPoll()
        composer.setPollChoice(0, "Tuesday")
        composer.setPollChoice(1, "Wednesday")
        window.layoutIfNeeded()
        let third = try #require(poll.fields.last)
        try #require(window.makeFirstResponder(third))
        let editor = try #require(third.currentEditor())
        let before = third.convert(third.bounds, to: nil)
        let transcript = open.controller.timeline.view.frame
        let scrollPosition = poll.choiceList.contentView.bounds.origin

        window.sendEvent(try Self.key("z", window, code: 6))
        if settleBeforeTab { window.layoutIfNeeded() }
        let fourth = try #require(poll.fields.dropFirst(3).first)
        let stable = third.convert(third.bounds, to: nil) == before && open.controller.timeline.view.frame == transcript
            && poll.choiceList.contentView.bounds.origin == scrollPosition
        let editingThird = third.currentEditor() === editor && window.firstResponder === editor && editor.string == "z"
        let beforeTab = poll.choiceList.contentView.documentVisibleRect.contains(fourth.frame)
        window.sendEvent(try Self.key("\t", window, code: 48))
        let focusedFourth = fourth.currentEditor() != nil && fourth.currentEditor() === window.firstResponder
        let afterTab = poll.choiceList.contentView.documentVisibleRect.contains(fourth.frame)
        await open.close()

        #expect(stable && editingThird)
        #expect(!settleBeforeTab || height != 480 || !beforeTab, "The minimum window clips the new choice until Tab reveals it")
        #expect(focusedFourth && afterTab)
    }

    /// The question can already be a saved draft. Returning from a successful poll must consume
    /// it before the next keystroke, including when Return came from a choice's field editor.
    @Test(arguments: [false, true])
    func startingAPollKeepsTheNextMessage(inChoice: Bool) async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        let keeper = try #require(open.controller.draftKeeper)
        let key = try #require(composer.draftKey)
        let surface = open.controller.pane.composerSurface
        let window = open.window
        window.becomeKey()
        composer.beginPoll()
        composer.textView.insertText("Which day?", replacementRange: NSRange(location: NSNotFound, length: 0))
        composer.setPollChoice(0, "Monday")
        composer.setPollChoice(1, "Tuesday")
        window.layoutIfNeeded()
        composer.keepDraftNow()
        let before = try await keeper.draft(for: key).read
        var starts = 0
        surface.sendPoll = { _, _ in starts += 1 }
        if inChoice {
            try #require(window.makeFirstResponder(surface.pollRow.fields[1]))
        }

        window.sendEvent(try Self.key("\r", window, code: 36))
        window.sendEvent(try Self.key("z", window, code: 6))
        composer.pollStarted()
        window.layoutIfNeeded()
        let focused = window.firstResponder === composer.textView
        let typing = composer.textView.string
        let after = try await keeper.draft(for: key).read
        composer.keepDraftNow()
        let recovered = try await keeper.draft(for: key).read
        let next = composer.textView.document
        await open.close()

        #expect(before != .none)
        #expect(starts == 1)
        #expect(focused && typing == "z")
        #expect(after == .none)
        #expect(recovered == .saved(next))
    }

    @Test(arguments: [false, true], [false, true])
    func reopeningAPollRestoresTheAnswerUnderEdit(immediate: Bool, throughSidebar: Bool) async throws {
        let open = try await Self.launch()
        let writer = try #require(open.controller.pane.composer)
        let window = open.window
        window.becomeKey()
        writer.beginPoll()
        writer.textView.insertText("When?", replacementRange: NSRange(location: NSNotFound, length: 0))
        for (index, text) in ["Sunday", "Monday", "Tuesday", "Wednesday 15:30"].enumerated() {
            writer.setPollChoice(index, text)
        }
        window.layoutIfNeeded()
        let row = open.controller.pane.composerSurface.pollRow
        let last = try #require(row.fields.dropFirst(3).first)
        try #require(window.makeFirstResponder(last))
        let editor = try #require(last.currentEditor() as? NSTextView)
        editor.setSelectedRange((editor.string as NSString).range(of: "30"))

        if throughSidebar {
            try #require(window.makeFirstResponder(open.session.list.table))
        }
        await open.scene.settled { open.session.open(open.rooms[1], origin: .keyboard) }
        // The test retains the outgoing editor. In the app its deinit can run here,
        // after the composer surface and answer fields have moved to the other room.
        writer.keepDraftNow()
        open.session.open(open.rooms[0], origin: .keyboard)
        let restored = try #require(open.controller.pane.composer)
        if !immediate { await open.scene.settle { restored.draftRestored } }
        window.sendEvent(try Self.key("4", window, code: 21))
        window.sendEvent(try Self.key("5", window, code: 23))
        await open.scene.settle { restored.draftRestored }
        let choice = restored.pollDraft?.choices.dropFirst(3).first
        let question = restored.textView.string
        await open.close()
        #expect(question == "When?")
        #expect(choice == "Wednesday 15:45")
    }

    /// B-101: removing another answer preserves the editor and removing the focused answer hands it to a neighbour.
    @Test func removingAPollChoiceKeepsTypingInTheAnswers() async throws {
        let open = try await Self.launch()
        let window = open.window
        let composer = try #require(open.controller.pane.composer)
        let poll = open.controller.pane.composerSurface.pollRow
        window.becomeKey()
        composer.beginPoll()
        composer.textView.insertText("Which day?", replacementRange: NSRange(location: NSNotFound, length: 0))
        for (index, answer) in ["Tuesday", "Wednesday", "Thursday"].enumerated() {
            composer.setPollChoice(index, answer)
        }
        window.layoutIfNeeded()
        let surviving = try #require(poll.fields.dropFirst(3).first)
        try #require(window.makeFirstResponder(surviving))
        let editor = try #require(surviving.currentEditor() as? NSTextView)
        let caret = editor.selectedRange()

        poll.removeButtons[2].performClick(nil)
        let keptEditor = poll.fields[2] === surviving && surviving.currentEditor() === editor
            && window.firstResponder === editor && editor.selectedRange() == caret
        window.sendEvent(try Self.key("k", window, code: 40))
        let typedInAnswer = composer.pollDraft?.choices == ["Tuesday", "Wednesday", "k", ""]
        window.layoutIfNeeded()
        let next = poll.fields[3]
        poll.removeButtons[2].performClick(nil)
        let focusedNext = poll.fields[2] === next && next.currentEditor() != nil && next.currentEditor() === window.firstResponder
        for index in 2..<20 {
            composer.setPollChoice(index, "Answer \(index + 1)")
        }
        window.layoutIfNeeded()
        try #require(window.makeFirstResponder(poll.fields[19]))
        let previous = poll.fields[18]
        poll.removeButtons[19].performClick(nil)
        let focusedPrevious = previous.currentEditor() != nil && previous.currentEditor() === window.firstResponder
        let question = composer.textView.string
        await open.close()

        #expect(keptEditor && typedInAnswer)
        #expect(focusedNext && focusedPrevious)
        #expect(question == "Which day?")
    }

    /// Typing with nothing or the room list holding the keyboard goes into the box, which takes the keyboard; the
    /// list's selection stays on the conversation shown (no conversation is chosen by its name's letters). A key
    /// equivalent is not typing, and a box that already has the keyboard is left to type for itself.
    @Test func typingOutsideTheBoxGoesIntoTheBoxAndNeverChoosesAConversation() async throws {
        let open = try await Self.launch()
        let composer = try #require(open.controller.pane.composer)
        let shell = try #require(open.window as? ShellWindow)
        let list = open.session.list.table
        let selected = list.selectedRow

        let unfocused = Self.unfocus(shell, from: composer)
        shell.sendEvent(try Self.key("h", shell))
        let fromNothing = (text: composer.textView.string, focused: shell.firstResponder === composer.textView)
        shell.makeFirstResponder(list)
        shell.sendEvent(try Self.key("o", shell))
        let fromList = (text: composer.textView.string, focused: shell.firstResponder === composer.textView, selected: list.selectedRow)
        shell.makeFirstResponder(list)
        let equivalent = shell.takesTypingForTheComposer(try Self.key("t", shell, modifiers: .command))
        shell.makeFirstResponder(composer.textView)
        let inBox = shell.takesTypingForTheComposer(try Self.key("x", shell))
        let shown = open.session.shownRoom
        await open.close()

        #expect(unfocused)
        #expect(fromNothing.text == "h" && fromNothing.focused)
        #expect(fromList.text == "ho" && fromList.focused)
        #expect(fromList.selected == selected)
        #expect(shown == open.rooms[0])
        #expect(!list.allowsTypeSelect)
        #expect(!equivalent)
        #expect(!inBox)
    }
}
