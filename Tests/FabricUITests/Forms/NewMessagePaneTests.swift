import AppKit
import FabricComponents
import FabricPresentation
import Foundation
import ImageIO
import FabricCore
import FabricSearch
import FabricStrings
import FabricTestTime
import Testing

@testable import FabricUI

/// New Message's pane (DESIGN.md 3.17.1): the To field's suggestions read and are chosen by a click, by ↓ and Return and
/// by an Accessibility press; each shows the name and the user ID; a full Matrix ID nobody found is offered as typed;
/// a search that found no one or could not read the directory says so; choosing people tells the window who is chosen,
/// a chip shows the person's picture, Return in the emptied field moves on to the composer unless nobody or a grey chip
/// is chosen, and Escape closes the suggestions first, then the pane.
@MainActor
struct NewMessagePaneTests {
    /// Ava, whom the account shares a room with.
    nonisolated private static let ava = try! UserId("@ava:example.org")
    /// Ben, whom only the directory lists.
    nonisolated private static let ben = try! UserId("@ben:example.org")

    /// A114: the recipient label shares the editor's first baseline and stays there if chips wrap.
    @Test func recipientLabelSharesTheNativeInputBaseline() async throws {
        let scene = try await Self.typed("")
        let field = scene.pane.field
        let label = try #require(Self.caption(in: scene.pane.view))
        let header = try #require(Self.parent(of: label, under: scene.pane.view))

        let caption = Self.baseline(label, in: header)
        let input = Self.baseline(field.input, in: field)
        let entry = field.convert(CGPoint(x: 0, y: input), to: header).y
        field.setTokens((1...12).map { PersonToken(unknown: "Example recipient \($0)") })
        scene.draw()
        let wrappedCaption = Self.baseline(label, in: header)

        #expect(label.font?.pointSize == 15 && field.input.font?.pointSize == 15)
        #expect(abs(caption - entry) <= 0.5)
        #expect(field.lineCount > 1 && abs(wrappedCaption - caption) <= 0.5)
        #expect(field.input.placeholder.string == L10n.newMessageAddRecipientPlaceholder())
    }

    private static func caption(in view: NSView) -> NSTextField? {
        if let label = view as? NSTextField, label.stringValue == L10n.newMessageTo() { return label }
        return view.subviews.lazy.compactMap { caption(in: $0) }.first
    }

    @Test func aLargePasteKeepsTheNextRecipientAndTheDraftReachable() async throws {
        let scene = try await Self.typed("")
        let pane = scene.pane
        let field = pane.field
        pane.focus(suggesting: false)
        pane.conversationFooterHeight = { 150 }
        let people = try (0..<13).map { try UserId("@publications.office.saturday.person.\($0):example.org") }
        field.add(people.map { PersonToken(user: $0, name: nil) })
        scene.draw()
        let caption = try #require(Self.caption(in: pane.view))
        let titles = try #require(Self.parent(of: caption, under: pane.view)).subviews.compactMap { $0 as? NSTextField }
        #expect(titles.contains { $0.stringValue.contains(L10n.newMessagePeople(count: 13)) })
        scene.window.setContentSize(NSSize(width: 400, height: 440))
        scene.draw()
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
        #expect(pane.headerHeight < 220)
        let clip = try #require(field.enclosingScrollView?.contentView)
        #expect(clip.documentVisibleRect.contains(field.input.frame))
        let first = try #require(field.chips.first)
        first.scrollToVisible(first.bounds)
        scene.draw()
        #expect(clip.documentVisibleRect.contains(first.frame))
        #expect(first.removeButton.accessibilityPerformPress())
        scene.draw()
        #expect(pane.people == Array(people.dropFirst()))
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { turn.resume() } }
        #expect(clip.documentVisibleRect.minY == 0)
        let lastChip = try #require(field.chips.last)
        scene.press(#selector(NSResponder.deleteBackward(_:)))
        #expect(clip.documentVisibleRect.contains(lastChip.frame) && lastChip.selectionInk != nil)
        let next = try #require(field.chips.first)
        next.scrollToVisible(next.bounds)
        scene.press(#selector(NSResponder.deleteBackward(_:)))
        #expect(clip.documentVisibleRect.contains(lastChip.frame) && pane.people.count == 12)
        try await scene.type("a")
        #expect(lastChip.selectionInk == nil)
        try await scene.type("")
        pane.focus(suggesting: false)
        scene.draw()
        #expect(clip.documentVisibleRect.contains(field.input.frame))
        #expect(titles.contains { $0.stringValue.contains(L10n.newMessagePeople(count: 12)) })

        let column = field.convert(.zero as NSPoint, to: pane.view).x
        let matches = try (0..<8).map { i in
            PersonSuggestion(user: try UserId("@publications.office.weekdays.person.\(i):example.org"), name: "Regional Communications", showsUserID: true)
        }
        pane.picker.show(matches)
        scene.draw()
        #expect(caption.frame.width >= caption.intrinsicContentSize.width)
        #expect(field.convert(.zero as NSPoint, to: pane.view).x == column)
        let panel = pane.picker.panel
        #expect(panel.frame.maxY <= pane.view.bounds.maxY - 150)
        let last = try #require(panel.rows.last)
        #expect(!last.visibleRect.intersects(last.bounds))
        #expect(panel.moveHighlight(-1))
        #expect(last.visibleRect.contains(last.bounds))
    }

    /// The view under `root` whose subviews hold `child`, found top down: `NSView.superview` is an `unowned(unsafe)`
    /// reference, which strict memory safety refuses outside an unsafe island.
    private static func parent(of child: NSView, under root: NSView) -> NSView? {
        if root.subviews.contains(where: { $0 === child }) {
            return root
        }
        return root.subviews.lazy.compactMap { parent(of: child, under: $0) }.first
    }

    /// Owner report 16: with the To field focused and empty, its placeholder draws on the line the same words take once
    /// typed, not on the 5 pt higher line AppKit's cell lays this font out on.
    @Test func recipientPlaceholderSitsOnTheLineTypedTextTakes() async throws {
        let scene = try await Self.typed("")
        // Installing the controller sizes this offscreen window to its fitting width. Give the field
        // enough room for the whole prompt, including punctuation that extends below the baseline.
        scene.window.setContentSize(NSSize(width: 800, height: 600))
        scene.draw()
        let input = scene.pane.field.input
        try #require(input.bounds.width >= input.placeholder.size().width)
        try #require(scene.window.makeFirstResponder(input))
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.insertionPointColor = .clear
        scene.draw()
        let placeholder = try #require(Self.inkRows(of: input))

        editor.insertText(L10n.newMessageToPlaceholder(), replacementRange: editor.selectedRange())
        #expect(scene.pane.field.tokens.isEmpty && editor.string == L10n.newMessageToPlaceholder())
        scene.draw()
        let typed = try #require(Self.inkRows(of: input))

        #expect(abs(placeholder.top - typed.top) <= 0.5 && abs(placeholder.bottom - typed.bottom) <= 0.5,
                "placeholder \(placeholder), typed \(typed) in a \(input.bounds.height) pt field")
    }

    /// The top and bottom, in points from the top, of everything `view` and its subviews draw.
    private static func inkRows(of view: NSView) -> (top: CGFloat, bottom: CGFloat)? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / view.bounds.height
        let rows = (0..<rep.pixelsHigh).filter { y in (0..<rep.pixelsWide).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.1 } }
        guard let first = rows.first, let last = rows.last else { return nil }
        return (CGFloat(first) / scale, CGFloat(last + 1) / scale)
    }

    /// A native control's first baseline in its parent's coordinates.
    private static func baseline(_ label: NSTextField, in parent: NSView) -> CGFloat {
        let face = label.alignmentRect(forFrame: label.frame)
        return parent.isFlipped ? face.minY + label.firstBaselineOffsetFromTop : face.maxY - label.firstBaselineOffsetFromTop
    }

    /// An Accessibility press on a suggestion (VoiceOver, Voice Control, an outside driver) chooses the person, as a
    /// click does.
    @Test func accessibilityPressOnASuggestionChoosesThePerson() async throws {
        let scene = try await Self.typed("av")
        let row = try #require(scene.pane.picker.panel.rows.first)

        let pressed = row.accessibilityPerformPress()

        #expect(pressed)
        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ava])
        #expect(scene.pane.picker.panel.isHidden)
    }

    /// The pressed suggestion and query survive a drag away, and a later click chooses the person once.
    @Test func suggestionCommitsOnlyOnReleaseInside() async throws {
        let scene = try await Self.typed("av")
        let panel = scene.pane.picker.panel
        let row = try #require(panel.rows.first as? SuggestionRowView)
        scene.pane.view.layoutSubtreeIfNeeded()
        let inside = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let outside = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.maxY + 1), to: nil)
        let down = try Self.pointer(.leftMouseDown, at: inside, in: scene.window)
        let drag = try Self.pointer(.leftMouseDragged, at: outside, in: scene.window)
        let cancel = try Self.pointer(.leftMouseUp, at: outside, in: scene.window)
        let release = try Self.pointer(.leftMouseUp, at: inside, in: scene.window)

        row.mouseDown(with: down)
        let holding = row.showingPress && scene.pane.field.tokens.isEmpty && !panel.isHidden
        row.mouseDragged(with: drag)
        let draggedOff = !row.showingPress && !panel.isHidden
        row.mouseUp(with: cancel)
        let cancelled = scene.pane.field.tokens.isEmpty && !panel.isHidden && panel.current?.user == Self.ava
        row.mouseUp(with: release)
        let unmatchedRelease = scene.pane.field.tokens.isEmpty
        row.mouseDown(with: down)
        row.mouseUp(with: release)

        #expect(holding)
        #expect(draggedOff)
        #expect(cancelled)
        #expect(unmatchedRelease)
        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ava])
        #expect(panel.isHidden)
    }

    /// Builds an event sent directly to the offscreen row.
    private static func pointer(_ type: NSEvent.EventType, at point: CGPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
    }

    @Test func recentsOfferJoinedRoomsWithoutSendingTheRoomNameToPeopleSearch() async throws {
        let scene = try await Self.typed("")
        let dm = try RoomId("!ava:example.org")
        let studio = try RoomId("!studio:example.org")
        let picker = scene.pane.picker
        picker.recent = [
            ForwardRecipient(room: dm, name: "Ava Chen", face: .person(Self.ava, photo: nil)),
            ForwardRecipient(room: studio, name: "Studio", face: .room(.closed)),
        ]
        scene.pane.focus()
        scene.draw()
        #expect(picker.panel.current?.user == Self.ava && picker.panel.rows.count == 2)
        scene.press(#selector(NSResponder.moveDown(_:)))
        #expect(picker.panel.currentRoom == studio)
        try await scene.type("#stu")
        #expect(scene.people.state == .none)
        #expect(picker.panel.rows.count == 1)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.requests == [.room(studio)] && scene.pane.field.tokens.isEmpty)
    }

    @Test func anAlternateAddressPicksTheRightRoomWithoutSearchingForPeople() async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        let room = try RoomId("!late:example.org")
        let address = try RoomAlias("#night-desk:example.org")
        picker.recent = [
            ForwardRecipient(
                room: room, name: "Late editions", face: .room(.closed), addresses: [try RoomAlias("#evening:example.org"), address]),
        ]
        try await scene.type(address.rawValue)
        let choice = try #require(picker.panel.rows.first)
        #expect(choice.accessibilityLabel()?.contains(address.rawValue) == true)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.requests == [.room(room)] && scene.people.state == .none)
    }

    @Test func compactRecipientsKeepTheDistinctPartAndHideKeycapsThatDoNotFit() async throws {
        let scene = try await Self.typed("")
        let one = try RoomId("!one:example.org")
        let two = try RoomId("!two:example.org")
        let labels = RoomListItem.addressLabels([
            one: "#publications-autumn-print-fr:example.org", two: "#publications-autumn-print-ar:example.org",
        ], own: Self.ava)
        let rooms = [one, two].map { ForwardRecipient(room: $0, name: "Production proofs", face: .room(.closed), identity: labels[$0]) }
        let panel = scene.pane.picker.panel
        scene.pane.picker.recent = rooms
        try await scene.type("#production")
        for width: CGFloat in [370, 800, 370] {
            scene.window.setContentSize(NSSize(width: width, height: 480))
            scene.draw()
            for (index, language) in ["fr", "ar"].enumerated() {
                let row = try #require(panel.rows.indices.contains(index) ? panel.rows[index] : nil)
                let body = try #require(row.subviews.compactMap { $0 as? CompactListRowView }.first)
                let key = try #require(row.subviews.compactMap { $0 as? EnterKeycapView }.first)
                #expect(body.detail.stringValue.hasSuffix(language))
                #expect(body.detail.attributedStringValue.size().width <= body.detail.bounds.width)
                #expect(body.detail.stringValue.contains("autumn") == (width == 800))
                #expect(key.isHidden || (!key.frame.isEmpty && row.bounds.contains(key.frame)))
            }
        }
        scene.pane.picker.show([
            PersonSuggestion(user: try UserId("@project.review.2027.contract.lead:example.org"), name: "Priya Chakravorty", showsUserID: true)
        ])
        scene.draw()
        let row = try #require(panel.rows.first)
        let key = try #require(row.subviews.compactMap { $0 as? EnterKeycapView }.first)
        #expect(key.isHidden)
    }

    @Test func aFirstDraftIdentifiesANamesakeAndNeverTruncatesAGroupToOnePerson() async throws {
        let scene = try await Self.typed("")
        let first = try UserId("@operations.team.communication.international.publications.office.print:example.org")
        let second = try UserId("@operations.team.communication.international.publications.office.digital:example.org")
        let name = "Jules Jackson · Global Communications and Publications"
        let matches = PersonSuggestion.list([(first, name), (second, name)])
        scene.pane.picker.show(matches)
        scene.pane.picker.choose(matches[0])
        func placeholder() -> ComposerPlaceholder {
            ComposerPlaceholder(subject: scene.pane.draftSubject(for: scene.pane.people), purpose: .message)
        }
        func narrow() -> String? {
            placeholder().fitted(to: 260) { text in
                (text.spoken as NSString).size(withAttributes: [.font: FormKit.bodyFont]).width
            }.name
        }
        #expect(placeholder().spoken.contains(first.rawValue))
        #expect(narrow()?.contains("print") == true)
        scene.pane.picker.show(PersonSuggestion.list([(second, name)]))
        scene.pane.picker.choose(matches[1])
        #expect(narrow() == "2 people")
        #expect(placeholder().spoken.contains(first.rawValue) && placeholder().spoken.contains(second.rawValue))
        scene.pane.field.remove(at: 0)
        #expect(narrow()?.contains("digital") == true)
    }

    @Test func typingAndReturningInOneTurnChoosesTheMatchInsteadOfTheFirstRecent() async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        picker.recent = [
            ForwardRecipient(room: try RoomId("!ben:example.org"), name: "Ben Ito", face: .person(Self.ben, photo: nil)),
            ForwardRecipient(room: try RoomId("!ava:example.org"), name: "Ava Chen", face: .person(Self.ava, photo: nil)),
        ]
        scene.pane.focus()
        #expect(picker.panel.current?.user == Self.ben)
        picker.field.text = "av"
        picker.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field.input))
        scene.press(#selector(NSResponder.insertNewline(_:)))
        await scene.people.settled()
        scene.draw()
        #expect(scene.pane.people == [Self.ava] && picker.panel.isHidden)
        #expect(scene.requests == [.people([Self.ava], unknown: false)])
    }

    @Test func aDirectoryFullOfMatchesKeepsTheChosenRecentAtTheSameRow() async throws {
        var script = ScriptedRoomGateways.Script()
        let many = try (0..<9).map { index in
            PersonResult(user: try UserId("@ben\(index):example.org"), displayName: UserText("Ben \(index)"), source: .directory)
        }
        script.people = { _ in PeopleSearchResult(people: many, serverFailure: nil) }
        let scene = PaneScene(gateways: ScriptedRoomGateways(script), photos: nil)
        let picker = scene.pane.picker
        picker.recent = [
            ForwardRecipient(room: try RoomId("!bern:example.org"), name: "Bern", face: .person(many[0].user, photo: nil)),
            ForwardRecipient(room: try RoomId("!ben:example.org"), name: "Ben Ito", face: .person(Self.ben, photo: nil)),
        ]
        scene.pane.focus()

        picker.field.text = "be"
        picker.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field.input))
        scene.press(#selector(NSResponder.moveDown(_:)))
        #expect(picker.panel.current?.user == Self.ben)
        await scene.people.settled()
        scene.draw()

        #expect(picker.panel.highlighted == 1)
        #expect(picker.panel.current?.user == Self.ben)
        #expect(picker.panel.suggestions.count == 8)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.requests == [.people([Self.ben], unknown: false)])
    }

    @Test func returningFromWritingKeepsTheHighlightedPersonAndAcceptsReturnImmediately() async throws {
        let scene = try await Self.typed("av")
        let picker = scene.pane.picker
        scene.press(#selector(NSResponder.moveDown(_:)))
        #expect(picker.panel.current?.user == Self.ben)
        picker.field.onEditing?(false)
        scene.draw()
        #expect(picker.panel.isHidden && picker.field.text == "av")
        scene.pane.focus()
        #expect(!picker.panel.isHidden && picker.panel.current?.user == Self.ben)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.requests == [.people([Self.ben], unknown: false)])
    }

    @Test func lookupFinishingWhileWritingWaitsForFocusAndDropsTheQueuedReturn() async throws {
        var script = ScriptedRoomGateways.Script()
        script.people = { _ in
            PeopleSearchResult(people: [PersonResult(user: Self.ava, displayName: UserText("Ava Chen"), source: .directory)], serverFailure: nil)
        }
        let scene = PaneScene(gateways: ScriptedRoomGateways(script), photos: nil)
        let picker = scene.pane.picker
        picker.field.text = "av"
        picker.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: picker.field.input))
        scene.press(#selector(NSResponder.insertNewline(_:)))
        picker.field.onEditing?(false)
        await scene.people.settled()
        scene.draw()
        #expect(picker.panel.isHidden && scene.requests.isEmpty)
        picker.field.input.onFocus?()
        scene.draw()
        #expect(!picker.panel.isHidden && picker.panel.current?.user == Self.ava)
        #expect(scene.requests.isEmpty && picker.field.tokens.isEmpty)
    }

    @Test func aRoomQuerySurvivesWritingWithoutBecomingAnInvalidPerson() async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        let rooms = try ["studio", "studio-notes"].map { title in
            ForwardRecipient(room: try RoomId("!\(title):example.org"), name: title, face: .room(.closed))
        }
        picker.recent = rooms
        try await scene.type("#stu")
        scene.press(#selector(NSResponder.moveDown(_:)))
        picker.field.onEditing?(false)
        scene.pane.focus()
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.people.state == .none)
        #expect(scene.requests == [.room(rooms[1].room)] && picker.field.tokens.isEmpty)
    }

    @Test(arguments: ["unique", "ambiguous", "changed", "writing", "dismissed", "unavailable"])
    func returnBeforeTheRoomListArrivesOnlyActsOnTheSameUnambiguousQuery(_ scenario: String) async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        picker.loadingRooms = true
        let room = try ForwardRecipientSearchTests.room("Summer plans")
        var rooms = [room]
        try await scene.type("#summer")
        #expect(picker.panel.notice == L10n.roomListLoading())
        scene.press(#selector(NSResponder.insertNewline(_:)))
        switch scenario {
        case "ambiguous": rooms.append(try ForwardRecipientSearchTests.room("Summer schedule"))
        case "changed": try await scene.type("#plans")
        case "writing": picker.field.onEditing?(false)
        case "dismissed": picker.hideSuggestions()
        default: break
        }
        picker.finishLoadingRooms(scenario == "unavailable" ? nil : rooms)
        #expect(scene.requests == (scenario == "unique" ? [.room(room.room)] : []))
        #expect(scene.people.state == .none)
        if scenario == "unavailable" { #expect(picker.panel.notice == L10n.searchPageUnavailable()) }
        if scenario == "writing" || scenario == "dismissed" { #expect(picker.panel.isHidden) }
    }

    @Test func commasAndReturnAfterEscapeDoNotTurnRoomNamesIntoPeople() async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        let room = try ForwardRecipientSearchTests.room("Photos, late edition")
        picker.recent = [room]
        try await scene.type("#Photos,")
        #expect(picker.field.tokens.isEmpty && picker.panel.currentRoom == room.room)
        scene.press(#selector(NSResponder.cancelOperation(_:)))
        #expect(picker.panel.isHidden)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(!picker.panel.isHidden && picker.field.tokens.isEmpty && scene.requests.isEmpty)
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(scene.requests == [.room(room.room)])
    }

    @Test func shortRecipientListScrollsToBothEndsAndNeverTurnsAMissingRoomIntoAPerson() async throws {
        let scene = try await Self.typed("")
        scene.window.setContentSize(NSSize(width: 450, height: 310))
        let picker = scene.pane.picker
        picker.recent = try (0..<8).map { i in
            ForwardRecipient(room: try RoomId("!studio\(i):example.org"), name: "Studio \(i)", face: .room(.closed))
        }
        scene.pane.focus()
        scene.draw()
        let first = try #require(picker.panel.rows.first)
        let last = try #require(picker.panel.rows.last)
        #expect(picker.panel.frame.maxY <= scene.pane.view.bounds.maxY)
        #expect(first.visibleRect.contains(first.bounds) && !last.visibleRect.intersects(last.bounds))
        scene.press(#selector(NSResponder.moveUp(_:)))
        #expect(last.visibleRect.contains(last.bounds) && !first.visibleRect.intersects(first.bounds))
        scene.press(#selector(NSResponder.moveDown(_:)))
        #expect(first.visibleRect.contains(first.bounds))
        try await scene.type("#missing")
        scene.press(#selector(NSResponder.insertNewline(_:)))
        #expect(picker.panel.notice == L10n.newMessageNoRoom())
        #expect(scene.requests.isEmpty && picker.field.tokens.isEmpty)
    }

    /// Narrowing the space for a visible list must resize its plate too. Returning from
    /// the composer starts at the first recipient, even if the last scroll was to the end.
    @Test func shrinkingAndReopeningRecentsKeepsTheActiveChoiceVisible() async throws {
        let scene = try await Self.typed("")
        let picker = scene.pane.picker
        let panel = picker.panel
        picker.recent = try (0..<8).map { i in
            ForwardRecipient(room: try RoomId("!studio\(i):example.org"), name: "Studio \(i)", face: .room(.closed))
        }
        scene.window.setContentSize(NSSize(width: 490, height: 500))
        scene.pane.focus()
        scene.draw()
        scene.press(#selector(NSResponder.moveUp(_:)))
        let last = try #require(panel.rows.last)
        let scroll = try #require(last.enclosingScrollView)
        let padding = panel.bounds.height - scroll.frame.height
        #expect(last.visibleRect.contains(last.bounds))
        scene.window.setContentSize(NSSize(width: 490, height: 314))
        scene.draw()
        #expect(panel.frame.maxY <= scene.pane.view.bounds.maxY)
        #expect(panel.bounds.height == scroll.frame.height + padding)
        #expect(last.visibleRect.contains(last.bounds))
        picker.hideSuggestions()
        scene.draw()
        scene.window.setContentSize(NSSize(width: 490, height: 273))
        scene.pane.focus()
        scene.draw()
        let first = try #require(panel.rows.first)
        #expect(panel.highlighted == 0 && first.visibleRect.contains(first.bounds))
        #expect(panel.frame.maxY <= scene.pane.view.bounds.maxY)
        #expect(panel.bounds.height == scroll.frame.height + padding)
    }

    /// ↓ then Return chooses the second person.
    @Test func downAndReturnChooseTheHighlightedPerson() async throws {
        let scene = try await Self.typed("av")

        scene.press(#selector(NSResponder.moveDown(_:)))
        scene.press(#selector(NSResponder.insertNewline(_:)))

        #expect(scene.pane.field.tokens.compactMap(\.user) == [Self.ben])
    }

    /// Every suggestion shows the name and the user ID, and VoiceOver reads both, the known person first.
    @Test func everySuggestionShowsAndReadsTheNameAndTheID() async throws {
        let typed = "av"

        let scene = try await Self.typed(typed)
        let panel = scene.pane.picker.panel

        #expect(panel.suggestions.map(\.user) == [Self.ava, Self.ben])
        #expect(panel.suggestions.allSatisfy { $0.showsUserID })
        #expect(
            panel.rows.map { $0.accessibilityLabel() } == [
                L10n.peopleSuggestionSpoken(name: UserText("Ava Chen"), userID: Self.ava.rawValue),
                L10n.peopleSuggestionSpoken(name: UserText("Ben Ito"), userID: Self.ben.rawValue),
            ])
        #expect(panel.rows.allSatisfy { $0.accessibilityLabel()?.contains("example.org") == true })
        #expect(panel.rows.map { $0.accessibilityRole() } == [.button, .button])
    }

    /// Short and long results fill the same field width. Same-name people remain distinguishable by their IDs.
    @Test func twoPeopleOfOneLongNameShowTheirNamesAndIDsWhole() async throws {
        let scene = try await Self.typed("")
        let name = "Field Planner With A Long Display Name"
        let long = [
            PersonSuggestion(user: try UserId("@fieldplanner:example.org"), name: name, showsUserID: true),
            PersonSuggestion(user: try UserId("@fieldplanner2:example.org"), name: name, showsUserID: true),
        ]
        let short = [PersonSuggestion(user: Self.ava, name: "Ava Chen", showsUserID: true)]
        let panel = scene.pane.picker.panel
        scene.window.setContentSize(NSSize(width: 800, height: 600))

        scene.pane.picker.show(long)
        scene.draw()
        let rows = panel.rows.compactMap { $0 as? SuggestionRowView }
        let cut = rows.filter { $0.bounds.width < $0.fittingWidth }.map { "\($0.bounds.width) of \($0.fittingWidth)" }
        let card = panel.alignmentRect(forFrame: panel.frame)
        let longRight = panel.convert(CGPoint(x: panel.bounds.maxX, y: 0), to: scene.pane.view).x
        let paneWidth = scene.pane.view.bounds.width
        scene.pane.picker.show(short)
        scene.draw()
        let shortWidth = panel.alignmentRect(forFrame: panel.frame).width

        #expect(rows.count == 2)
        #expect(cut.isEmpty, "rows cut: \(cut), panel \(card.width) pt")
        #expect(longRight <= paneWidth, "the panel ends at \(longRight) in a pane \(paneWidth) pt wide")
        #expect(abs(shortWidth - card.width) < 0.5 && shortWidth > 600, "\(shortWidth)")
    }

    /// A full Matrix ID nobody found is offered as typed, and choosing it makes a person chip.
    @Test func fullMatrixIDNobodyFoundIsOfferedAsTyped() async throws {
        let stranger = "@stranger:remote.test"
        let scene = try await Self.typed(stranger)

        let offered = scene.pane.picker.panel.suggestions.map(\.user.rawValue)
        scene.press(#selector(NSResponder.insertNewline(_:)))

        #expect(offered == [stranger])
        #expect(scene.pane.picker.panel.notice == nil)
        #expect(scene.pane.field.tokens.map(\.user?.rawValue) == [stranger])
    }

    /// Text that finds no one says so and names the way out: the full Matrix ID on the account's server.
    @Test func searchThatFindsNoOneSaysSo() async throws {
        let typed = "zz top"

        let scene = try await Self.typed(typed)
        let panel = scene.pane.picker.panel

        #expect(panel.isHidden == false)
        #expect(panel.suggestions.isEmpty)
        #expect(panel.notice == L10n.peopleSearchNoMatch(server: "example.org"))
    }

    /// A directory the server would not search (disabled, refused, unreachable) says so under the people found here.
    @Test func directoryThatCannotBeSearchedSaysSo() async throws {
        let typed = "av"

        let scene = try await Self.typed(typed, failure: .failed(.serverTransient))
        let panel = scene.pane.picker.panel

        #expect(panel.suggestions.map(\.user) == [Self.ava, Self.ben])
        #expect(panel.notice == L10n.peopleSearchDirectoryFailed(server: "example.org"))
    }

    /// Choosing a person tells the window who is chosen, so it can show the conversation with exactly them; removing
    /// the chip tells it nobody is.
    @Test func choosingAndRemovingPeopleTellsTheWindowWhoIsChosen() async throws {
        let scene = try await Self.typed("av")

        scene.press(#selector(NSResponder.insertNewline(_:)))
        let chosen = scene.requests
        scene.pane.field.remove(at: 0)

        #expect(chosen == [.people([Self.ava], unknown: false)])
        #expect(scene.requests == [.people([Self.ava], unknown: false), .people([], unknown: false)])
    }

    /// Committing and removing an unmatched recipient immediately show and clear its recovery hint.
    @Test func chipThatFindsNoOneIsTold() async throws {
        let scene = try await Self.typed("unmatched")

        let committed = scene.pane.picker.commitTyped()
        let chip = try #require(scene.pane.field.chips.first)
        let message = scene.pane.notice.stringValue
        let visible = !scene.pane.notice.isHidden
        let help = chip.accessibilityHelp()
        let removed = chip.removeButton.accessibilityPerformPress()

        #expect(committed && visible && message == L10n.newMessageUnknownChosen())
        #expect(help?.isEmpty == false && removed)
        #expect(scene.pane.notice.isHidden && scene.pane.field.tokens.isEmpty)
        #expect(scene.requests == [.people([], unknown: true), .people([], unknown: false)])
    }

    /// Return in the emptied To field moves the cursor on to the composer under the pane.
    @Test func returnInTheEmptiedFieldAsksForTheComposer() async throws {
        let scene = try await Self.typed("av")
        scene.press(#selector(NSResponder.insertNewline(_:)))

        scene.press(#selector(NSResponder.insertNewline(_:)))

        #expect(scene.requests.last == .focusComposer)
    }

    /// Nobody chosen, or a grey chip that finds no one: Return in the empty field says so under the To row and does not
    /// move on.
    @Test func returnWithNobodyOrAGreyChipSaysSoAndStays() async throws {
        let scene = try await Self.typed("")

        scene.pane.returnInEmptyField()
        let nobody = scene.pane.notice.stringValue
        scene.pane.field.add(PersonToken(unknown: "zz top"))
        scene.pane.returnInEmptyField()
        let grey = scene.pane.notice.stringValue

        #expect(nobody == L10n.newMessageNobodyChosen())
        #expect(grey == L10n.newMessageUnknownChosen())
        #expect(!scene.requests.contains(.focusComposer))
    }

    /// The line of a suspended account stays under the To row while chips come and go, and gives way to Return's own
    /// reason only while that shows.
    @Test func restrictionLineStaysWhileChipsChange() async throws {
        let scene = try await Self.typed("av")
        let line = L10n.newMessageSuspendedLine(server: "example.org")

        scene.pane.restriction = line
        let shown = scene.pane.notice.stringValue
        scene.press(#selector(NSResponder.insertNewline(_:)))
        let afterChip = scene.pane.notice.stringValue

        #expect(shown == line)
        #expect(afterChip == line)
        #expect(!scene.pane.notice.isHidden)
    }

    @Test func arrowKeysKeepEightRowsAndTheirPictureSubscriptions() throws {
        let photos = DeliveringPhotos(image: try DeliveringPhotos.plainImage(), delayed: true)
        let panel = PeopleSuggestionsView()
        panel.photos = photos
        let people = try (0..<12).map {
            PersonSuggestion(user: try UserId("@sam\($0):example.org"), name: "Sam", showsUserID: true)
        }

        for count in [7, 8, 12] {
            panel.show(Array(people.prefix(count)))
            #expect((panel.notice != nil) == (count > 8))
        }
        let original = panel.rows.map(ObjectIdentifier.init)
        let subscriptions = photos.asked
        for index in 1...8 {
            #expect(panel.moveHighlight(1))
            #expect(panel.current?.user == people[index % 8].user)
        }

        #expect(panel.rows.map(ObjectIdentifier.init) == original)
        #expect(photos.asked == subscriptions)
        #expect(photos.deliverPending() == 8)
        #expect(panel.rows.map(ObjectIdentifier.init) == original)
    }

    /// A chosen person's chip shows their picture, as their suggestion did.
    @Test func chipShowsTheChosenPersonsPicture() async throws {
        let photos = DeliveringPhotos(image: try DeliveringPhotos.plainImage())
        let scene = try await Self.typed("av", photos: photos)

        scene.press(#selector(NSResponder.insertNewline(_:)))
        let chip = try #require(scene.pane.field.chips.first)

        #expect(photos.asked.contains(Self.ava))
        #expect(chip.avatar?.content == .photo(photos.image))
    }

    /// Escape closes the open suggestions first and keeps the pane; a second Escape asks the window to close it.
    @Test func escapeClosesTheSuggestionsThenThePane() async throws {
        let scene = try await Self.typed("av")

        scene.press(#selector(NSResponder.cancelOperation(_:)))
        let afterFirst = (scene.pane.picker.panel.isHidden, scene.requests)
        scene.press(#selector(NSResponder.cancelOperation(_:)))

        #expect(afterFirst.0)
        #expect(afterFirst.1.isEmpty)
        #expect(scene.requests == [.cancel])
    }

    /// The pane's controls are named for Accessibility: the pane and the To field.
    @Test func paneControlsAreNamed() async throws {
        let typed = ""

        let scene = try await Self.typed(typed)

        #expect(scene.pane.view.accessibilityLabel() == L10n.newMessagePaneTitle())
        #expect(scene.pane.field.input.accessibilityLabel() == L10n.newMessageToLabel())
    }

    /// A pane in a window, its search answering Ava (known here) and Ben (the directory) for "av", no one otherwise,
    /// with `failure` as the directory's, its pictures from `photos`, after `text` was typed and the search's answer
    /// drawn.
    private static func typed(_ text: String, failure: PeopleDirectoryFailure? = nil, photos: DeliveringPhotos? = nil) async throws -> PaneScene {
        var script = ScriptedRoomGateways.Script()
        script.people = { typed in
            typed == "av"
                ? PeopleSearchResult(
                    people: [
                        PersonResult(user: ava, displayName: UserText("Ava Chen"), source: .local),
                        PersonResult(user: ben, displayName: UserText("Ben Ito"), source: .directory),
                    ], serverFailure: failure)
                : PeopleSearchResult(people: [], serverFailure: failure)
        }
        let scene = PaneScene(gateways: ScriptedRoomGateways(script), photos: photos)
        if !text.isEmpty {
            try await scene.type(text)
        }
        return scene
    }
}

/// Records subscriptions and can hold their deliveries through a keyboard interaction.
@MainActor
private final class DeliveringPhotos: SuggestionPhotos {
    /// The picture delivered for everyone.
    let image: CGImage
    /// The people whose pictures were asked for.
    private(set) var asked: [UserId] = []
    /// The last token's number.
    private var last = 0

    private let delayed: Bool
    private var pending: [SuggestionPhotoToken: (CGImage) -> Void] = [:]

    /// Pictures that are all `image`.
    init(image: CGImage, delayed: Bool = false) {
        self.image = image
        self.delayed = delayed
    }

    /// A 1 × 1 image, decoded from a PNG.
    static func plainImage() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Records the subscription and schedules its delivery.
    func subscribe(_ user: UserId, known: MxcUri?, pixels: Int, deliver: @escaping (CGImage) -> Void) -> SuggestionPhotoToken {
        asked.append(user)
        last += 1
        let token = SuggestionPhotoToken(last)
        if delayed { pending[token] = deliver } else { deliver(image) }
        return token
    }

    func deliverPending() -> Int {
        let callbacks = pending.values
        pending.removeAll()
        for callback in callbacks { callback(image) }
        return callbacks.count
    }

    /// A removed row no longer receives its picture.
    func release(_ token: SuggestionPhotoToken) { pending[token] = nil }
}

/// A New Message pane in an offscreen window over scripted gateways, with what it asked of the window.
@MainActor
private final class PaneScene {
    let gateways: ScriptedRoomGateways
    let people: PeopleSuggestionsModel
    let pane: NewMessagePaneController
    let window: NSWindow
    /// What the pane asked.
    private(set) var requests: [NewMessageRequest] = []
    /// The pictures, kept while the pane holds them weakly.
    private let photos: DeliveringPhotos?

    /// A scene over `gateways`, pictured from `photos`.
    init(gateways: ScriptedRoomGateways, photos: DeliveringPhotos?) {
        let time = ManualTimeSource().timeSource
        self.gateways = gateways
        self.photos = photos
        people = PeopleSuggestionsModel(finder: gateways, time: time)
        pane = NewMessagePaneController(people: people, server: "example.org", photos: photos)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentViewController = pane
        pane.onRequest = { [weak self] request in self?.requests.append(request) }
        draw()
    }

    /// Types `text` into the To field as keystrokes do and draws the search's answer.
    func type(_ text: String) async throws {
        pane.field.text = text
        pane.field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.field.input))
        await people.settled()
        draw()
    }

    /// Presses `key` in the To field.
    func press(_ key: Selector) {
        _ = pane.field.control(pane.field.input, textView: NSTextView(), doCommandBy: key)
        draw()
    }

    /// Runs the window's constraint and layout pass, in which the pane applies its models.
    func draw() {
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
