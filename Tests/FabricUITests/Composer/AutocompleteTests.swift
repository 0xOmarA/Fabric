import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricRichText
import FabricTestTime
import FabricUI
import Testing

/// Autocomplete (ES 1.8.6 rule 4, I18N-03): the query at the caret, off-main suggestions, keys through
/// `doCommand(by:)`, a popup that never becomes key.
@MainActor
@Suite
struct AutocompleteTests {
    @Test func literalUsernamesInCodeDoNotOfferPeopleOrInterceptReturn() async {
        let source = ListSuggestions(names: ["Alice"])
        let fixture = ComposerControllerFixture(suggestions: source)
        fixture.type("```Sources/* @alice")
        await fixture.controller.autocompleteSettled()
        #expect(fixture.controller.popupVisibility == .hidden)
        #expect(source.requestCount == 0)
        #expect(fixture.controller.textView.string == "Sources/* @alice")
    }

    @Test func changingOrCancellingAfterReturnWhileLookingUpAMemberKeepsTheTypedText() async {
        for cancel in [false, true] {
            let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice"]))
            fixture.type("@al")
            await fixture.controller.autocompleteSettled()
            fixture.type("i")
            fixture.pressReturn()
            if cancel {
                fixture.controller.dismissSuggestions()
            } else {
                fixture.type("c")
            }
            await fixture.controller.autocompleteSettled()
            #expect(fixture.controller.textView.string == (cancel ? "@ali" : "@alic"))
        }
    }

    @Test func movingTheCaretAwayReturnsTheKeyboardAndCancelsAnOutstandingLookup() async {
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice"]))
        let controller = fixture.controller
        fixture.type("Hi @al")
        await controller.autocompleteSettled()
        #expect(controller.popupVisibility == .visible)
        controller.textView.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(controller.popupVisibility == .hidden)

        controller.textView.setSelectedRange(NSRange(location: 6, length: 0))
        fixture.type("i")
        controller.textView.setSelectedRange(NSRange(location: 0, length: 2))
        await controller.autocompleteSettled()
        #expect(controller.suggestions.isEmpty)
    }

    @Test func returnDuringRefinementAcceptsOnlyTheSamePersonIfStillMatched() async {
        for next in ["i", "f", "z"] {
            let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred"]))
            fixture.type("@al")
            await fixture.controller.autocompleteSettled()
            fixture.type(next)
            fixture.pressReturn()
            await fixture.controller.autocompleteSettled()
            if next == "i" {
                #expect(fixture.controller.textView.document == RichDocument(blocks: [
                    .paragraph([.mention(.user(ComposerFixture.alice), [.text("Alice")]), .text(" ")])
                ]))
                #expect(fixture.controller.suggestions.isEmpty)
            } else {
                #expect(fixture.controller.textView.string == "@al" + next)
            }
            #expect(fixture.sender.sent.isEmpty)
        }
    }

    @Test func continuingAfterTabKeepsTheWordBoundaryAndNeverChangesPeople() async {
        for suffix in ["ice", "fred", "ex", "ice:elsewhere.org"] {
            let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred"]))
            fixture.type("Ask @al")
            await fixture.controller.autocompleteSettled()
            fixture.type(suffix)
            fixture.controller.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
            fixture.type("for help.")
            await fixture.controller.autocompleteSettled()
            if suffix == "ice" {
                #expect(fixture.controller.textView.document == RichDocument(blocks: [
                    .paragraph([.text("Ask "), .mention(.user(ComposerFixture.alice), [.text("Alice")]), .text(" for help.")])
                ]))
            } else {
                #expect(fixture.controller.textView.string == "Ask @al" + suffix + " for help.")
            }
            #expect(fixture.sender.sent.isEmpty)
        }
    }

    /// One trigger case: a line up to the caret and the query it gives.
    struct TriggerCase: Sendable, CustomTestStringConvertible {
        /// The line up to the caret.
        let line: String
        /// Where the line sits in the message.
        let position: MessageLinePosition
        /// The expected query, if any.
        let query: AutocompleteQuery?

        /// The line in test output.
        var testDescription: String { line }
    }

    /// Triggers at word starts only; `/` only at the message start; `:` needs two characters.
    nonisolated static let triggers: [TriggerCase] = [
        TriggerCase(line: "hi @al", position: .first, query: AutocompleteQuery(kind: .member, text: "al", range: NSRange(location: 3, length: 3))),
        TriggerCase(line: "#roo", position: .later, query: AutocompleteQuery(kind: .room, text: "roo", range: NSRange(location: 0, length: 4))),
        TriggerCase(line: "/me", position: .first, query: AutocompleteQuery(kind: .command, text: "me", range: NSRange(location: 0, length: 3))),
        TriggerCase(line: "/me", position: .later, query: nil),
        TriggerCase(line: "x :sm", position: .first, query: AutocompleteQuery(kind: .emoji, text: "sm", range: NSRange(location: 2, length: 3))),
        TriggerCase(line: "x :s", position: .first, query: nil),
        TriggerCase(line: "mail@example", position: .first, query: nil),
        TriggerCase(line: "@alice done", position: .first, query: nil),
    ]

    /// Each line gives its query. The trigger is a pure function, so the cases run off the main actor.
    @Test(arguments: triggers)
    nonisolated func triggerGivesItsQuery(_ trigger: TriggerCase) {
        let line = trigger.line

        let query = AutocompleteTrigger.query(inLine: line, lineStart: 0, position: trigger.position)

        #expect(query == trigger.query)
    }

    /// The complete Matrix ID stays selectable even when its server or localpart exceeds the short name lookup window.
    @Test nonisolated func longMatrixIDKeepsItsWholeReplacementRange() {
        let address = "@" + String(repeating: "a", count: 198) + ":example.org"

        let query = AutocompleteTrigger.query(inLine: "Hello " + address, lineStart: 17, position: .later)

        #expect(query?.kind == .member)
        #expect(query?.text == String(address.dropFirst()))
        #expect(query?.range == NSRange(location: 23, length: address.utf16.count))
    }

    /// Typing `@al` asks the source off the main actor and shows its matches; Return accepts the first as a pill
    /// followed by a space and sends nothing.
    @Test func memberSuggestionIsAcceptedAsAPill() async {
        let source = ListSuggestions(names: ["Alice", "Alfred", "Bob"])
        let fixture = ComposerControllerFixture(suggestions: source)
        fixture.type("hi @al")
        await fixture.controller.autocompleteSettled()
        let shown = fixture.controller.suggestions.map(\.title)

        fixture.pressReturn()

        #expect(shown == ["Alice", "Alfred"])
        #expect(!source.anyRequestOnMain)
        #expect(fixture.controller.textView.document == RichDocument(blocks: [.paragraph([.text("hi "), .mention(.user(ComposerFixture.alice), [.text("Alice")]), .text(" ")])]))
        #expect(fixture.controller.textView.string == "hi \u{FFFC} ")
        #expect(fixture.sender.sent.isEmpty)
    }

    /// The handle that distinguishes a draft mention must not become authored text.
    @Test func anIdentifiedPillKeepsTheOriginalWordsAndSpeaksItsTarget() throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        let user = ComposerFixture.alice
        let message = RichDocument(blocks: [.paragraph([.text("ask "), .mention(.user(user), [.text("Sam Rivera")])])])
        view.setDocument(message, handles: [user])
        let range = NSRange(location: 0, length: view.string.utf16.count)
        let read = try #require(view.accessibilityAttributedString(for: range))
        let labels = try AttributedString(read, including: \.emoteAccessibility).runs.compactMap { $0.emoteAttachmentLabel }
        #expect(labels == ["@Sam Rivera, \(user.rawValue)"])
        #expect(view.document == message)
        #expect(MentionExtractor.mentions(in: view.document).users == [user])
    }

    /// Keyboard selection of an invitee survives later directory matches for the same prefix.
    @Test func roomMatchesRemainUsableWhileTheDirectoryIsLoading() async {
        let gate = ClockFreeLatch()
        let source = HeldDirectory(local: ListSuggestions(names: ["Alice", "Alfred"]), gate: gate)
        let fixture = ComposerControllerFixture(suggestions: source)
        fixture.type("@al")
        await gate.untilHeld(atLeast: 1)
        let local = fixture.controller.suggestions.map(\.title)

        fixture.controller.composer(fixture.controller.textView, popupCommand: .next)
        gate.open()
        await fixture.controller.autocompleteSettled()
        let all = fixture.controller.suggestions.map(\.title)
        fixture.pressReturn()

        #expect(local == ["Alice", "Alfred"] && all == ["Alice", "Alfred", "Alba"])
        #expect(fixture.controller.textView.document == RichDocument(blocks: [
            .paragraph([.mention(.user(try! UserId("@alfred:example.org")), [.text("Alfred")]), .text(" ")])
        ]))
    }

    /// Return already chooses the row with the keycap. Each arrow moves one row.
    @Test func upAfterDownReturnsToTheInitialSuggestion() async {
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred"]))
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()

        fixture.controller.composer(fixture.controller.textView, popupCommand: .next)
        fixture.controller.composer(fixture.controller.textView, popupCommand: .previous)
        fixture.pressReturn()

        #expect(fixture.controller.textView.document == RichDocument(blocks: [
            .paragraph([.mention(.user(try! UserId("@alice:example.org")), [.text("Alice")]), .text(" ")])
        ]))
    }

    /// A slow account directory alongside immediately available room members.
    private struct HeldDirectory: MemberDirectorySuggestions {
        let local: ListSuggestions
        let gate: ClockFreeLatch

        @concurrent func suggestions(for query: AutocompleteQuery, limit: Int) async -> [AutocompleteSuggestion] {
            await local.suggestions(for: query, limit: limit)
        }

        @concurrent func directorySuggestions(for text: String, after local: [AutocompleteSuggestion], limit: Int) async -> [AutocompleteSuggestion] {
            await gate.pass()
            return [AutocompleteSuggestion(title: "Alba", insertion: .text("Alba"))]
        }
    }

    /// The suggestion at `row` of `fixture`'s popup, as VoiceOver reaches it: the cell of the row.
    static func suggestion(_ row: Int, of fixture: ComposerControllerFixture) throws -> SuggestionCell {
        let table = fixture.controller.autocompletePopup.table
        return try #require(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SuggestionCell)
    }

    /// A VoiceOver user (or Voice Control, Switch Control, any Accessibility client) presses the second suggestion: it
    /// is accepted as a pill as Tab accepts the selected one, and the popup closes. The row reads as a cell inside the
    /// cell, which reads nothing itself (a press on the cell would answer failure out of process).
    @Test func pressingASuggestionThroughAccessibilityAcceptsIt() async throws {
        let alfred = try UserId("@alfred:example.org")
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred"]))
        fixture.type("hi @al")
        await fixture.controller.autocompleteSettled()
        let row = try Self.suggestion(1, of: fixture)
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 32)

        let pressed = row.pressTarget.accessibilityPerformPress()

        #expect(pressed)
        #expect(row.pressTarget.accessibilityRole() == .cell && row.pressTarget.accessibilityLabel()?.hasPrefix("Alfred") == true)
        #expect(!row.isAccessibilityElement() && row.accessibilityLabel() == nil)
        #expect(fixture.controller.textView.document == RichDocument(blocks: [.paragraph([.text("hi "), .mention(.user(alfred), [.text("Alfred")]), .text(" ")])]))
        #expect(fixture.controller.popupVisibility == .hidden)
        #expect(fixture.sender.sent.isEmpty)
    }

    /// A selected suggestion shows its held face, cancels a release outside, and accepts a complete click once.
    @Test func clickingASuggestionAcceptsIt() async throws {
        let alfred = try UserId("@alfred:example.org")
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alfred"]))
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()
        let row = try Self.suggestion(0, of: fixture)
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 32)
        row.layoutSubtreeIfNeeded()
        let inside = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let below = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.minY - 1), to: nil)
        let click = try Self.pointer(.leftMouseDown, at: inside)
        let drag = try Self.pointer(.leftMouseDragged, at: below)
        let outsideRelease = try Self.pointer(.leftMouseUp, at: below)
        let insideRelease = try Self.pointer(.leftMouseUp, at: inside)

        let plate = try #require(row.subviews.compactMap { $0 as? ComposerCompletionPlate }.first)

        let first = row.acceptsFirstMouse(for: click)
        let hit = row.hitTest(NSPoint(x: SuggestionCell.inset + SuggestionCell.picture + SuggestionCell.pictureGap + 4, y: 16))
        try #require(hit === row, "a click on the title lands on \(hit.map { String(describing: type(of: $0)) } ?? "nothing"), not the row")
        row.mouseDown(with: click)
        let afterDown = (fixture.controller.textView.string, fixture.controller.popupVisibility, plate.alphaValue)
        row.mouseDragged(with: drag)
        row.mouseUp(with: outsideRelease)
        let afterCancel = (fixture.controller.textView.string, fixture.controller.popupVisibility, plate.alphaValue)
        row.mouseUp(with: insideRelease)
        let afterUnmatchedUp = fixture.controller.textView.string
        row.mouseDown(with: click)
        row.mouseUp(with: insideRelease)

        #expect(first)
        #expect(afterDown.0 == "@al" && afterDown.1 == .visible && afterDown.2 == 1)
        #expect(afterCancel.0 == "@al" && afterCancel.1 == .visible && afterCancel.2 == 0)
        #expect(afterUnmatchedUp == "@al")
        #expect(fixture.controller.textView.document == RichDocument(blocks: [.paragraph([.mention(.user(alfred), [.text("Alfred")]), .text(" ")])]))
        #expect(fixture.controller.popupVisibility == .hidden)
    }

    /// Builds a test-only pointer event delivered directly to the suggestion in its offscreen panel.
    private static func pointer(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// The suggestion list hides while the app is inactive, as AppKit hides it, in every running app; a test copy whose
    /// stand-in person attends reads the app as active, so its list stays: `AttentionReading` answers, and a composer
    /// built with the stand-in's reading makes a panel that does not hide.
    @Test func suggestionListHidesWhileInactiveUnlessTheStandInAttends() {
        let observed = AttentionReading.observed
        let attended = AttentionReading.standIn(SuiteAttention(.attended))
        let idle = AttentionReading.standIn(SuiteAttention(.idle))

        let shipping = ComposerControllerFixture().controller.autocompletePanel.hidesOnDeactivate
        let standIn = ComposerControllerFixture(attention: attended).controller.autocompletePanel.hidesOnDeactivate

        #expect(observed.hidesSurfacesWhileInactive && idle.hidesSurfacesWhileInactive && !attended.hidesSurfacesWhileInactive)
        #expect(shipping)
        #expect(!standIn)
    }

    /// One Down followed by Tab accepts the second row. Escape closes the popup without changing the text.
    @Test func popupKeysMoveAcceptAndDismiss() async throws {
        let alfred = try UserId("@alfred:example.org")
        let source = ListSuggestions(names: ["Alice", "Alfred"])
        let fixture = ComposerControllerFixture(suggestions: source)
        fixture.type("@al")
        await fixture.controller.autocompleteSettled()

        fixture.controller.textView.doCommand(by: #selector(NSResponder.moveDown(_:)))
        fixture.controller.textView.doCommand(by: #selector(NSResponder.insertTab(_:)))
        let accepted = fixture.controller.textView.document
        fixture.type("@b")
        await fixture.controller.autocompleteSettled()
        fixture.controller.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        #expect(accepted == RichDocument(blocks: [.paragraph([.mention(.user(alfred), [.text("Alfred")]), .text(" ")])]))
        #expect(fixture.controller.popupVisibility == .hidden)
        #expect(!fixture.controller.autocompletePanel.canBecomeKey)
        #expect(fixture.controller.textView.string.hasSuffix(" @b"))
    }

    /// Nothing is completed while text is marked: an input method's `@` composition starts no request.
    @Test func markedTextStartsNoRequest() async {
        let source = ListSuggestions(names: ["Alice"])
        let fixture = ComposerControllerFixture(suggestions: source)

        fixture.controller.textView.setMarkedText("@al", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await fixture.controller.autocompleteSettled()

        #expect(source.requestCount == 0)
        #expect(fixture.controller.popupVisibility == .hidden)
    }

    /// A wait for the completions to settle ends when its task is cancelled while a request is still unanswered, so a
    /// caller that stops waiting is never held by an answer that never comes; the request is answered and shown later
    /// (CR-W13-152).
    @Test func cancelledWaitForTheCompletionsEndsWhileARequestIsUnanswered() async {
        let gate = ClockFreeLatch()
        let source = ListSuggestions(names: ["Alice"], answeringAt: gate)
        let fixture = ComposerControllerFixture(suggestions: source)
        let controller = fixture.controller
        let waiters = Activity.tracked()
        fixture.type("@al")
        await gate.untilHeld(atLeast: 1)
        let waiting: @MainActor () async -> Void = { await controller.autocompleteSettled() }
        let waiter = waiters.root("test.autocompleteSettled", operation: waiting)
        await waiters.quiescent()
        let parked = waiters.snapshot?.parked

        waiter.cancel()
        await waiters.quiescent()
        let afterCancel = waiters.snapshot?.live
        gate.open()
        await waiter.value
        await controller.autocompleteSettled()

        #expect(parked == ["test.autocompleteSettled"])
        #expect(afterCancel == 0)
        #expect(controller.suggestions.map(\.title) == ["Alice"])
    }
}
