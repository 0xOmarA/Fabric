import AppKit
import FabricCore
import FabricPresentation
@testable import FabricSearch
import FabricUI
import Foundation
import Synchronization
import Testing

/// The search surfaces' AppKit parts (DESIGN.md 3.6, C63, C64): the toolbar field's scope, placeholder and typed rows,
/// the results card's controls, and a message card's chip, label and body.
@MainActor
struct SearchSurfaceTests {
    /// The room of the tests.
    static let room = try! RoomId("!design:example.org")

    /// A hit of `text` in the room.
    static func hit(_ event: String, _ text: String, kind: SearchHitKind = .message) -> SearchHit {
        SearchHit(event: try! EventId(event), room: room, key: SearchDocKey(rawValue: 1 << 20), text: UserText(text), kind: kind, emphasis: .queryTerms)
    }

    /// A field in a window, with its controller; the field draws with `cell` when one is given.
    static func field(cell: NSSearchFieldCell? = nil) -> (SearchFieldController, NSWindow) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        window.contentView = host
        let field = NSSearchField(frame: NSRect(x: 200, y: 460, width: 325, height: 28))
        if let cell {
            field.cell = cell
        }
        host.addSubview(field)
        let controller = SearchFieldController(field: field)
        controller.attach(to: window, host: host)
        return (controller, window)
    }

    /// Types `text` into the field as the field editor reports a change.
    static func type(_ text: String, into controller: SearchFieldController) {
        controller.field.stringValue = text
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: controller.field))
    }

    /// The search field is the toolbar band's field, and the window's search controller drives that field.
    @Test func searchFieldIsTheToolbarsCentredItem() {
        // Arrange
        let toolbar = MainToolbar()

        // Act
        let controller = SearchFieldController(field: toolbar.searchField)

        // Assert
        #expect(toolbar.searchField === toolbar.band.searchField)
        #expect(controller.field === toolbar.searchField)
        #expect(toolbar.searchField.delegate === controller)
    }

    /// The placeholder names the account's server, or its full user ID when another signed-in account shares the
    /// server.
    @Test func windowTitleAndSearchPlaceholderNameTheAccount() {
        // Arrange
        let (controller, window) = Self.field()

        // Act
        controller.name(server: "example.org", user: nil)
        let alone = controller.field.placeholderString
        controller.name(server: "example.org", user: "@noor:example.org")
        let shared = controller.field.placeholderString
        window.close()

        // Assert
        #expect(alone == "Search all of \u{2068}example.org\u{2069}")
        #expect(shared == "Search \u{2068}@noor:example.org\u{2069}")
    }

    /// Find in Conversation scopes the field: the placeholder and the trailing label name the conversation, the panel
    /// lists the query row alone, Return submits the query in that conversation, and clearing the text ends the scope.
    @Test func findInConversationScopesTheField() {
        // Arrange
        let (controller, window) = Self.field()
        controller.name(server: "example.org", user: nil)
        var submitted: [(String, SearchScopeChoice)] = []
        controller.onSubmit = { submitted.append(($0, $1)) }

        // Act
        controller.scope(to: Self.room, name: SearchScopeName(name: "design-review", glyph: .number))
        let placeholder = controller.field.placeholderString
        Self.type("glass", into: controller)
        let content = controller.content
        let label = controller.scopeLabel.stringValue
        controller.act(on: 0)
        Self.type("", into: controller)
        let cleared = (controller.scope, controller.field.placeholderString)
        window.close()

        // Assert
        #expect(placeholder == "Search in \u{2068}#design-review\u{2069}")
        #expect(content == .typing([.query("glass")]))
        #expect(label == "in \u{2068}#design-review\u{2069}")
        #expect(submitted.map(\.0) == ["glass"])
        #expect(submitted.map(\.1) == [.conversation(Self.room)])
        #expect(cleared.0 == .everywhere)
        #expect(cleared.1 == "Search all of \u{2068}example.org\u{2069}")
    }

    /// The trailing label of a field scoped by Find in Conversation sits on the field's trailing side, just before the
    /// clear button: at the right end of a left-to-right field, and at the left end, right of the clear button, in a field
    /// whose cell mirrors for a right-to-left language (its clear button at the left end, its text from the right), so the
    /// query never runs under it (W13.2's Arabic S4 drew "glass" over the label while it kept the right end).
    @Test func scopeLabelSitsBeforeTheClearButtonInEitherDirection() {
        // Arrange
        let (leftToRight, first) = Self.field()
        let (rightToLeft, second) = Self.field(cell: ClearAtLeftSearchFieldCell(textCell: ""))
        leftToRight.name(server: "example.org", user: nil)
        rightToLeft.name(server: "example.org", user: nil)
        let name = SearchScopeName(name: "design-review", glyph: .number)
        leftToRight.scope(to: Self.room, name: name)
        rightToLeft.scope(to: Self.room, name: name)

        // Act
        Self.type("glass", into: leftToRight)
        Self.type("glass", into: rightToLeft)
        let label = (leftToRight.scopeLabel.frame, rightToLeft.scopeLabel.frame)
        let hidden = [leftToRight.scopeLabel.isHidden, rightToLeft.scopeLabel.isHidden]
        let clear = (rightToLeft.field.cell as? NSSearchFieldCell)?.cancelButtonRect(forBounds: rightToLeft.field.bounds) ?? .zero
        first.close()
        second.close()

        // Assert
        #expect(hidden == [false, false])
        #expect(abs(label.0.maxX - (325 - 26)) < 0.01, "\(label.0)")
        #expect(label.1.minX == 26, "\(label.1)")
        #expect(label.1.minX >= clear.maxX, "\(label.1) \(clear)")
        #expect(label.1.maxX < 325 / 2, "\(label.1)")
    }

    /// A query of the whole account draws no label beside it: Slack's field holds the query and the clear button only,
    /// and the server's name is never painted there (the lead saw "example.org" at the field's right end). Fails if the
    /// label shows, or names the server, while the field is not scoped.
    @Test func unscopedQueryDrawsNoServerName() {
        // Arrange
        let (controller, window) = Self.field()
        controller.name(server: "example.org", user: nil)

        // Act
        Self.type("glass", into: controller)
        let label = (controller.scopeLabel.isHidden, controller.scopeLabel.stringValue)
        window.close()

        // Assert
        #expect(label.0, "the field drew \"\(label.1)\" beside the query")
    }

    /// The text of `string` with each attachment written as "[lock]".
    static func drawn(_ string: NSAttributedString?) -> String {
        guard let string, let attributed = try? AttributedString(string, including: \.appKit) else {
            return ""
        }
        return attributed.runs.map { run in run.appKit.attachment == nil ? String(attributed[run.range].characters) : "[lock]" }.joined()
    }

    /// A private room is never written with "#" in search, as the sidebar and the composer name it: the scoped field's
    /// placeholder and trailing label, the results' scope chip and a thread's context line each draw the padlock
    /// straight before "Design Review"; a public room keeps "#design-review".
    @Test func privateRoomScopeAndThreadDrawThePadlockNotNumber() {
        // Arrange
        let (controller, window) = Self.field()
        controller.name(server: "example.org", user: nil)
        let header = SearchResultsHeaderView()
        let sender = SearchSender(user: try! UserId("@ben:example.org"), name: "Ben Ortiz")
        let thread = SearchMessageCard(
            hit: Self.hit("$t", "Q3 plans"), context: .thread(roomName: "Design Review", mark: .privateRoom), sender: sender, time: "9:52 AM",
            onServer: false, marks: [])

        // Act
        controller.scope(to: Self.room, name: SearchScopeName(name: "Design Review", glyph: .lock))
        let placeholder = Self.drawn(controller.field.placeholderAttributedString)
        Self.type("glass", into: controller)
        let label = Self.drawn(controller.scopeLabel.attributedStringValue)
        header.showScope(conversation: SearchScopeName(name: "Design Review", glyph: .lock), scoped: true)
        header.layoutSubtreeIfNeeded()
        let segment = (Self.drawn(header.scope.chips[1].words.attributedStringValue), header.scope.chips[1].accessibilityLabel())
        header.showScope(conversation: SearchScopeName(name: "design-review", glyph: .number), scoped: true)
        header.layoutSubtreeIfNeeded()
        let publicSegment = (Self.drawn(header.scope.chips[1].words.attributedStringValue), header.scope.chips[1].accessibilityLabel())
        let context = Self.drawn(SearchMessageCardView(card: thread).context.attributedStringValue)
        window.close()

        // Assert
        #expect(placeholder == "Search in \u{2068}[lock]Design Review\u{2069}")
        #expect(label == "in \u{2068}[lock]Design Review\u{2069}")
        #expect(segment.0 == "In \u{2068}[lock]Design Review\u{2069}")
        #expect(segment.1 == "In \u{2068}Design Review\u{2069}")
        #expect(publicSegment.0 == "In \u{2068}#design-review\u{2069}")
        #expect(publicSegment.1 == "In \u{2068}#design-review\u{2069}")
        #expect(context == "Thread in \u{2068}[lock]Design Review\u{2069}")
        #expect(SearchWords.context(.thread(roomName: "design-review", mark: .publicRoom)) == "Thread in \u{2068}#design-review\u{2069}")
    }

    /// Search's padlock is the outline `lock` the sidebar and the composer's placeholder draw, not a filled one, and it is
    /// drawn in the words' own ink: a translucent label's lock is as translucent as its words, never opaque under them.
    /// The outline shows on a row through the lock's body a third of the way up from its foot, which is clear a quarter
    /// of the way in from its leading side, where a filled body is ink.
    @Test func searchPadlockIsTheOutlineLockInTheWordsInk() throws {
        // Arrange
        let ink = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.6)
        let font = FabricFont.font(size: 12.5, weight: .regular, design: .standard)
        let text = SearchLockText.text("in Design Review", name: "Design Review", attributes: [.font: font, .foregroundColor: ink])
        let runs = try AttributedString(text, including: \.appKit).runs
        let attachment = try #require(runs.compactMap { $0.appKit.attachment }.first)
        let image = try #require(attachment.image)

        // Act
        let side = (width: Int(image.size.width * 2), height: Int(image.size.height * 2))
        let grid = try PixelGrid(drawing: image, width: side.width, height: side.height)
        let alphas = (0..<side.width).flatMap { x in (0..<side.height).map { y in grid[x: x, y: y].alpha } }
        let inkWidth = Int((image.size.width - 4) * 2)
        let bodyRow = side.height - 1 - side.height / 3
        let inside = grid[x: inkWidth / 4 + 1, y: bodyRow].alpha

        // Assert
        #expect(attachment.image != nil)
        #expect((alphas.max() ?? 0) > 0.4)
        #expect((alphas.max() ?? 1) <= 0.62, "the lock's ink is more opaque than its words'")
        #expect(inside < 0.2, "the body is filled")
    }

    /// The scoped field's trailing words and their padlock share one colour fixed for the field's appearance, light and
    /// dark: a system colour left to the toolbar's vibrant drawing would set the words apart from the padlock's picture,
    /// which is drawn plain (the padlock then showed far brighter than the words). The colour is the band field's
    /// placeholder ink, light on the aubergine field in both appearances as Slack's words are: the window's light
    /// secondary ink drew them dark on the band.
    @Test func scopeWordsAndPadlockShareOneFixedInk() throws {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let (controller, window) = Self.field()
            controller.field.appearance = NSAppearance(named: appearance.name)
            controller.name(server: "example.org", user: nil)

            // Act
            controller.scope(to: Self.room, name: SearchScopeName(name: "Design Review", glyph: .lock))
            Self.type("glass", into: controller)
            let label = controller.scopeLabel.attributedStringValue
            let words = label.fontAttributes(in: NSRange(location: 0, length: 1))[.foregroundColor] as? NSColor
            window.close()

            // Assert
            let expected = BandSearchField.secondaryInk(in: appearance)
            let field = FabricColor.resolved(.bandSearchFill, in: appearance)
            let drawn = words.flatMap { $0.usingColorSpace(.sRGB) }.map {
                SRGBValue(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent, alpha: $0.alphaComponent)
            }
            #expect(words?.type == .componentBased, "\(appearance): \(String(describing: words))")
            #expect(words?.cgColor.components == expected.cgColor.components, "\(appearance)")
            #expect((drawn.map { $0.over(field).contrast(with: field) } ?? 0) >= 4.5, "\(appearance): the words are dark on the band")
            #expect(Self.drawn(label) == "in \u{2068}[lock]Design Review\u{2069}")
        }
    }

    /// The band field's scope words and clear cross are Slack's slightly translucent light ink on the aubergine field
    /// (white at 88 percent in light, the gallery's search), never solid #FFFFFF; dark keeps `railLabel`'s #FBEFFF at 90
    /// percent and Increase Contrast keeps the ink solid.
    @Test func bandFieldScopeWordsAndCrossAreSlacksTranslucentInk() {
        // Arrange
        let field = BandSearchField()
        field.appearance = NSAppearance(named: .aqua)

        // Act
        let light = BandSearchField.secondaryInk(in: .light)
        let dark = BandSearchField.secondaryInk(in: .dark)
        let contrast = BandSearchField.secondaryInk(in: .highContrastLight)
        field.viewDidChangeEffectiveAppearance()

        // Assert
        #expect(abs(light.alphaComponent - 0.88) < 0.001, "\(light)")
        #expect(abs(dark.alphaComponent - 0.9) < 0.001, "\(dark)")
        #expect(contrast.alphaComponent == 1)
        #expect(field.clearInk.cgColor.components == light.cgColor.components)
    }

    /// Each keystroke asks for the conversations matching the text then in the field; an answer for older text is
    /// dropped, so the panel lists the newest text's matches only, after the query row.
    @Test func conversationSuggestionsFollowEachKeystroke() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.describer = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        let general = SearchConversation(
            room: try! RoomId("!general:example.org"), name: "general", mark: .publicRoom, line: .members(9), membership: .joined, encrypted: false)

        // Act
        Self.type("g", into: controller)
        Self.type("gl", into: controller)
        await describer.waitForAsked(2)
        await describer.answer("gl", with: [glass])
        await describer.answer("g", with: [general, glass])
        await controller.settled()
        let requests = controller.matchRequests
        let content = controller.content
        window.close()

        // Assert
        #expect(requests == ["g", "gl"])
        #expect(content == .typing([.query("gl"), .conversation(glass)]))
    }

    /// The owner's report of 2026-11-18 ("the app seems to be full of these flickers"): typing letter by letter never
    /// shows the panel empty, between a letter and its answer the rows already listed stay (each keeps its view and its
    /// place), and when the answer comes a row whose content did not change is not configured again while the rows that
    /// go are removed. Fails if a letter drops the matches until its answer (the panel collapsed to its query row and
    /// grew again), if the panel makes its rows anew, or if it draws a row again that shows the same.
    @Test func typingLetterByLetterKeepsTheRowsThatStay() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.describer = describer
        func conversation(_ name: String) -> SearchConversation {
            SearchConversation(room: try! RoomId("!\(name):example.org"), name: name, mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        }
        let general = conversation("general")
        let glass = conversation("glass")
        let guide = conversation("guide")
        func seen() -> PanelFrame {
            PanelFrame(controller.suggestions)
        }
        let glassKey = SearchSuggestionRowView.Key.conversation(glass.room)

        // Act
        Self.type("g", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("g", with: [general, glass, guide])
        await controller.settled()
        let answeredG = seen()
        Self.type("gl", into: controller)
        let waitingGL = seen()
        await describer.waitForAsked(2)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answeredGL = seen()
        Self.type("gl", into: controller)
        let sameText = seen()
        await describer.waitForAsked(3)
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answeredAgain = seen()
        window.close()

        // Assert
        let frames: [(String, PanelFrame)] = [("g answered", answeredG), ("gl waiting", waitingGL), ("gl answered", answeredGL), ("gl again", sameText), ("gl answered again", answeredAgain)]
        for (name, frame) in frames {
            #expect(!frame.hidden && !frame.rows.isEmpty, "the panel showed nothing at \(name)")
        }
        #expect(waitingGL.rows == answeredG.rows, "the rows listed went while gl's answer was on its way: \(waitingGL.rows)")
        for key in answeredG.rows {
            #expect(waitingGL.views[key] == answeredG.views[key] && waitingGL.tops[key] == answeredG.tops[key], "\(key) was made again or moved while gl's answer was on its way")
        }
        let expectedRows: [SearchSuggestionRowView.Key] = [.query, glassKey]
        #expect(answeredGL.rows == expectedRows)
        #expect(answeredGL.views[glassKey] == answeredG.views[glassKey], "glass, which stayed, got another view")
        #expect(answeredGL.configured[glassKey] == waitingGL.configured[glassKey], "glass, showing the same, was configured again when gl's answer came")
        #expect(answeredAgain.views == answeredGL.views && answeredAgain.configured == answeredGL.configured, "the same text and answer drew rows again")
    }

    /// The owner's report of 2026-11-18: someone on his server he never wrote to did not appear. Typing a name lists,
    /// under People after the conversations, the people this Mac knows and then the homeserver's user directory's, each
    /// asking for their photo; choosing one opens their profile. Fails if the panel lists no people, lists the
    /// directory's before the known ones, draws a person without asking for their photo, or opens something else.
    @Test func typingANameListsTheHomeserversPeople() async throws {
        // Arrange
        let (controller, window) = Self.field()
        controller.describer = AnsweringRecents(recents: [])
        let avatars = SearchPersonPhotoTests.LateAvatars()
        controller.avatars = avatars
        let photo = try MxcUri("mxc:" + "//example.org/avery")
        let ava = SearchPerson(user: try UserId("@ava:example.org"), name: "Ava Chen")
        let avery = SearchPerson(user: try UserId("@avery:example.org"), name: "Avery Park", photo: photo)
        let people = SearchPeopleLookup(source: AnsweringPeople(knownPeople: ["ava": [ava]], directoryPeople: ["ava": [avery]]), pause: .milliseconds(300)) { _ in }
        controller.people = people
        var opened: [UserId] = []
        controller.onOpenProfile = { opened.append($0) }

        // Act
        Self.type("ava", into: controller)
        await people.settled()
        await controller.settled()
        let content = controller.content
        let asked = avatars.waiting.map(\.uri)
        let index = try #require(controller.suggestions.rowViews.firstIndex { $0.model.key == .person(avery.user) })
        controller.act(on: index)
        window.close()

        // Assert
        #expect(content == .typing([.query("ava"), .person(ava), .person(avery)]))
        #expect(asked == [photo])
        #expect(opened == [avery.user])
    }

    /// The field asked the account's matches for "gl" when it forgets the account (the account left): the answer, which
    /// comes after, reaches neither the panel nor the field's next refresh, though the field still holds "gl".
    @Test func aMatchesReadHeldAcrossForgettingTheAccountShowsNothing() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.describer = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        Self.type("gl", into: controller)
        await describer.waitForAsked(1)

        // Act
        controller.forgetAccount()
        await describer.answer("gl", with: [glass])
        await controller.settled()
        let answered = controller.content
        controller.refresh()
        let refreshed = controller.content
        window.close()

        // Assert
        #expect(answered == .hidden)
        #expect(refreshed == .typing([.query("gl")]))
    }

    /// The first account's recents are being read when the account leaves and the field is set up for the next account:
    /// the first account's answer, which comes after, is never kept, so the field focused again shows nothing until the
    /// next account's recents are read, and then lists them only. The field must hold focus first, or no recents would be
    /// asked for to wait on.
    @Test func aRecentsReadHeldAcrossTheNextAccountsSetupShowsOnlyTheNextAccounts() async throws {
        // Arrange
        let (controller, window) = Self.field()
        let first = GatedRecents()
        controller.describer = first
        controller.recents = { [Self.room] }
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        let general = SearchConversation(
            room: try! RoomId("!general:example.org"), name: "general", mark: .publicRoom, line: .members(9), membership: .joined, encrypted: false)
        window.makeFirstResponder(controller.field)
        controller.noteFocus()
        try #require(controller.focused)
        await first.waitForAsked(1)

        // Act
        controller.forgetAccount()
        controller.describer = AnsweringRecents(recents: [general])
        controller.recents = { [general.room] }
        await first.answer(with: [glass])
        await controller.settled()
        window.makeFirstResponder(nil)
        window.makeFirstResponder(controller.field)
        controller.noteFocus()
        let onFocus = controller.content
        await controller.settled()
        let nextRecents = controller.content
        window.close()

        // Assert
        #expect(onFocus == .hidden)
        #expect(nextRecents == .recents([general], photos: [], photosExpanded: false))
    }

    /// ↓ moves the selection, Return acts on the selected row (a conversation opens and the field clears), Escape
    /// clears the field and reports it.
    @Test func arrowsReturnAndEscapeReachThePanelThroughTheField() async {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.describer = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        var opened: [RoomId] = []
        var escaped = 0
        controller.onOpenConversation = { opened.append($0) }
        controller.onEscape = { escaped += 1 }
        Self.type("glass", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("glass", with: [glass])
        await controller.settled()
        let editor = NSTextView()

        // Act
        let first = controller.suggestions.selection
        let moved = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:)))
        let second = controller.suggestions.selection
        _ = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let afterReturn = controller.field.stringValue
        controller.describer = nil
        Self.type("again", into: controller)
        _ = controller.control(controller.field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let afterEscape = (controller.field.stringValue, controller.content)
        await controller.settled()
        window.close()

        // Assert
        #expect(first == 0)
        #expect(moved)
        #expect(second == 1)
        #expect(opened == [Self.room])
        #expect(afterReturn == "")
        #expect(afterEscape.0 == "")
        #expect(afterEscape.1 == .hidden)
        #expect(escaped == 1)
    }

    /// The views under `view` that VoiceOver reads as rows, in tree order.
    static func rows(under view: NSView) -> [NSView] {
        view.subviews.flatMap { subview in
            (subview.isAccessibilityElement() && subview.accessibilityRole() == .row ? [subview] : []) + rows(under: subview)
        }
    }

    /// Without the keyboard: an Accessibility press on the panel's "Search for" row submits the query, and a press on a
    /// conversation's row opens it, as a click does (VoiceOver, Voice Control, Switch Control).
    @Test func pressingASuggestionRowThroughAccessibilityActsOnIt() async throws {
        // Arrange
        let (controller, window) = Self.field()
        let describer = GatedDescriber()
        controller.describer = describer
        let glass = SearchConversation(room: Self.room, name: "glass-experiments", mark: .publicRoom, line: .members(4), membership: .joined, encrypted: false)
        var submitted: [String] = []
        var opened: [RoomId] = []
        controller.onSubmit = { text, _ in submitted.append(text) }
        controller.onOpenConversation = { opened.append($0) }
        Self.type("glass", into: controller)
        await describer.waitForAsked(1)
        await describer.answer("glass", with: [glass])
        await controller.settled()
        let rows = Self.rows(under: controller.suggestions)
        let labels = rows.map { $0.accessibilityLabel() ?? "" }
        let query = try #require(rows.first)
        let conversation = try #require(rows.first { $0.accessibilityLabel()?.contains("glass-experiments") == true })

        // Act
        let pressedQuery = query.accessibilityPerformPress()
        try #require(pressedQuery && submitted == ["glass"], "the query row's press submitted nothing: \(submitted)")
        Self.type("glass", into: controller)
        await describer.waitForAsked(2)
        await describer.answer("glass", with: [glass])
        await controller.settled()
        let again = try #require(Self.rows(under: controller.suggestions).first { $0.accessibilityLabel()?.contains("glass-experiments") == true })
        let pressedConversation = again.accessibilityPerformPress()
        window.close()

        // Assert
        #expect(labels.count >= 2, "\(labels)")
        #expect(conversation !== query)
        #expect(pressedQuery && pressedConversation)
        #expect(submitted == ["glass"])
        #expect(opened == [Self.room])
    }

    /// The field's action, which an Accessibility confirm sends, submits a typed query as Return does; with the field
    /// empty (the clear button's action) it submits nothing; and the field sends it only for the whole string, never
    /// while typing pauses.
    @Test func confirmingTheFieldSubmitsATypedQuery() async throws {
        // Arrange
        let (controller, window) = Self.field()
        var submitted: [String] = []
        controller.onSubmit = { text, _ in submitted.append(text) }
        let field = controller.field
        let action = try #require(field.action)

        // Act
        Self.type("budget", into: controller)
        let sent = field.sendAction(action, to: field.target)
        Self.type("", into: controller)
        _ = field.sendAction(action, to: field.target)
        window.close()

        // Assert
        #expect(sent)
        #expect(submitted == ["budget"])
        #expect(field.sendsWholeSearchString)
    }

    /// The results card holds no filter beyond the scope control and the four tabs: no from:, in: or date chips, no
    /// pop-ups and no sort menu. The scope control is Fabric's own pair of Slack filter chips, no system segmented
    /// control.
    @Test func searchHasNoFilterChips() {
        // Arrange
        let header = SearchResultsHeaderView()
        header.showScope(conversation: SearchScopeName(name: "social", glyph: .number), scoped: false)

        // Act
        header.layoutSubtreeIfNeeded()
        let controls = Self.controls(in: header)

        // Assert
        #expect(controls.filter { $0 is SearchScopeControl }.count == 1)
        #expect(controls.filter { $0 is NSSegmentedControl || $0 is NSPopUpButton || $0 is NSComboBox }.isEmpty)
        #expect(header.scope.chips.map(\.label) == ["Everywhere", "In \u{2068}#social\u{2069}"])
        #expect(header.tabs.map { $0.accessibilityLabel() } == ["All 0", "Messages 0", "Conversations 0", "Files 0"])
        #expect(controls.count == 1 + 4)
    }

    /// The suggestions' selected row is Slack's full-bleed blue bar with white words (`search/007`: #1163A2), drawn in
    /// `prefsNavSelected` whatever accent the person chose, light and dark; the other rows draw no fill.
    @Test func selectedSuggestionIsSlacksBlueBarNotTheAccent() throws {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let panel = SearchSuggestionsView()
            panel.appearance = NSAppearance(named: appearance.isDark ? .darkAqua : .aqua)
            panel.frame = CGRect(x: 0, y: 0, width: 560, height: 120)

            // Act
            panel.show(.typing([.query("glass"), .messagePerson(try UserId("@ben:example.org"))]), selection: 0)
            panel.layoutSubtreeIfNeeded()
            let rows = Self.rows(in: panel)
            let fills = rows.map { $0.layer?.backgroundColor?.components }
            let rowWidths = rows.map(\.frame.width)

            // Assert
            let blue = FabricColor.resolved(.prefsNavSelected, in: appearance).color.cgColor.components
            #expect(rows.count == 2)
            #expect(fills[0] == blue, "\(appearance)")
            #expect(fills[1]?.last == 0, "\(appearance)")
            #expect(rowWidths.allSatisfy { abs($0 - panel.frame.width) <= 2 }, "\(rowWidths)")
        }
    }

    /// A search waiting on the server shows Slack's arc spinner, never the system's (`search/031`): the results card's
    /// server row while it searches, and the add-people suggestions while the user directory is read; the arc is drawn
    /// in `spinnerArc` in light and dark, and hides once the row moves on.
    @Test func serverAndPeopleSearchesSpinSlacksArc() {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let row = SearchServerRowView(target: nil, action: nil)
            row.appearance = NSAppearance(named: appearance.isDark ? .darkAqua : .aqua)
            row.frame = CGRect(x: 0, y: 0, width: 532, height: 60)
            let people = PeopleSuggestionsView()
            people.appearance = row.appearance

            // Act
            row.show(.searching)
            row.layoutSubtreeIfNeeded()
            let searching = (row.spinner.isHidden, row.spinner.arc.strokeColor?.components, row.spinner.frame.size)
            row.show(.noneFound)
            let finished = row.spinner.isHidden
            people.show([], searching: "example.org")
            let peopleSpinner = people.searchSpinner

            // Assert
            #expect(!searching.0, "\(appearance)")
            #expect(searching.1 == FabricColor.resolved(.spinnerArc, in: appearance).color.cgColor.components, "\(appearance)")
            #expect(searching.2 == CGSize(width: 16, height: 16))
            #expect(finished)
            #expect(peopleSpinner.map { $0.isDescendant(of: people) && !$0.isHidden } == true)
            #expect(Self.progressIndicators(in: row).isEmpty && Self.progressIndicators(in: people).isEmpty)
        }
    }

    /// The system progress indicators under `view`.
    static func progressIndicators(in view: NSView) -> [NSProgressIndicator] {
        view.subviews.flatMap { sub in ((sub as? NSProgressIndicator).map { [$0] } ?? []) + progressIndicators(in: sub) }
    }

    /// The rows under `view` that VoiceOver reads as rows, depth first.
    static func rows(in view: NSView) -> [NSView] {
        view.subviews.flatMap { sub -> [NSView] in
            (sub.isAccessibilityElement() && sub.accessibilityRole() == .row) ? [sub] : rows(in: sub)
        }
    }

    /// The scope chips are drawn as Slack draws its search filters (`search/021`, `search/023`, `search/024`), light and
    /// dark: 28 pt, radius 6, 8 pt apart, the words in 13 pt Semibold; the chosen chip filled with `filterChipChosen`
    /// and worded in `filterChipChosenText` with no edge; the other on `cardBackground` with `bodyText` words and a 1 pt
    /// `controlEdge`. Choosing the second chip moves the fill to it.
    @Test func scopeChipsAreSlacksFilterChips() throws {
        for appearance in [DesignAppearance.light, .dark] {
            // Arrange
            let header = SearchResultsHeaderView()
            header.appearance = NSAppearance(named: appearance.isDark ? .darkAqua : .aqua)
            header.frame = CGRect(x: 0, y: 0, width: 532, height: SearchResultsViewController.headerHeight)
            header.showScope(conversation: SearchScopeName(name: "social", glyph: .number), scoped: false)

            // Act
            header.layoutSubtreeIfNeeded()
            header.scope.layoutSubtreeIfNeeded()
            let chips = header.scope.chips
            let before = chips.map { $0.layer?.backgroundColor?.components }
            let words = chips.map { ($0.words.attributedStringValue.fontAttributes(in: NSRange(location: 0, length: 1))[.foregroundColor] as? NSColor)?.cgColor.components }
            header.scope.selectedSegment = 1
            chips.forEach { $0.layoutSubtreeIfNeeded() }
            let after = chips.map { $0.layer?.backgroundColor?.components }

            // Assert
            let chosen = FabricColor.resolved(.filterChipChosen, in: appearance).color.cgColor.components
            let card = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor.components
            #expect(chips.count == 2)
            #expect(chips.allSatisfy { $0.frame.height == 28 && $0.layer?.cornerRadius == 6 })
            #expect(chips[1].frame.minX - chips[0].frame.maxX == 8)
            #expect(chips.allSatisfy { ($0.words.font?.pointSize ?? 0) == 13 })
            #expect(chips.allSatisfy { $0.words.frame.width >= $0.words.fittingSize.width - 0.5 }, "a chip's words are cut")
            #expect(before[0] == chosen, "\(appearance)")
            #expect(before[1] == card, "\(appearance)")
            #expect(words[0] == FabricColor.resolved(.filterChipChosenText, in: appearance).color.cgColor.components, "\(appearance)")
            #expect(words[1] == FabricColor.resolved(.bodyText, in: appearance).color.cgColor.components, "\(appearance)")
            #expect(after[0] == card && after[1] == chosen, "\(appearance)")
            #expect(chips.map { $0.accessibilityValue() as? Bool } == [false, true])
            #expect(header.scope.accessibilityRole() == .radioGroup)
        }
    }

    /// A hit only the server found shows the "On Server" chip and ends its VoiceOver label with "on server"; a local hit
    /// shows neither.
    @Test func serverOnlyHitShowsOnServerInMetaAndVoiceOver() {
        // Arrange
        let context = SearchCardContext.room(name: "design-review", mark: .privateRoom)
        let sender = SearchSender(user: try! UserId("@ben:example.org"), name: "Ben Ortiz")
        let server = SearchMessageCard(hit: Self.hit("$s", "Q3 plans"), context: context, sender: sender, time: "9:52 AM", onServer: true, marks: ["plans"])
        let local = SearchMessageCard(hit: Self.hit("$l", "Q3 plans"), context: context, sender: sender, time: "9:52 AM", onServer: false, marks: ["plans"])

        // Act
        let serverView = SearchMessageCardView(card: server)
        let localView = SearchMessageCardView(card: local)

        // Assert
        #expect(!serverView.chip.isHidden)
        #expect(localView.chip.isHidden)
        #expect(serverView.pressTarget.accessibilityLabel() == "design-review, Ben Ortiz, 9:52 AM, Q3 plans, on server")
        #expect(localView.pressTarget.accessibilityLabel() == "design-review, Ben Ortiz, 9:52 AM, Q3 plans")
        #expect(serverView.accessibilityLabel() == nil && !serverView.isAccessibilityElement())
    }

    /// A message card is a 10 pt card inset 14 pt from the list's sides; its body stops at four lines; its matched words
    /// are Semibold; its context line names the room, a thread's room or the person. The date follows the sender's bold
    /// name in grey on the name's baseline, as Slack's results set it (`search/021`), not at the card's corner.
    @Test func messageResultsAreMessageCards() {
        // Arrange
        let long = Array(repeating: "glass board review notes", count: 40).joined(separator: " ")
        let card = SearchMessageCard(
            hit: Self.hit("$a", "Keep regular glass"), context: .room(name: "glass-experiments", mark: .publicRoom),
            sender: SearchSender(user: nil, name: "Noor Haddad"), time: "8:50 AM", onServer: false, marks: ["glass"])
        let view = SearchMessageCardView(card: card)
        view.frame = NSRect(x: 0, y: 0, width: 532, height: SearchRowMetrics.height(of: .message(card), width: 532))

        // Act
        view.layoutSubtreeIfNeeded()
        let body = SearchMessageCardView.body(of: card)
        let matched = Self.font(of: body, at: 13)
        let plain = Self.font(of: body, at: 0)

        // Assert
        let nameBaseline = view.name.frame.minY + (view.name.font?.ascender ?? 0)
        let timeBaseline = view.time.frame.minY + (view.time.font?.ascender ?? 0)
        let nameWords = view.name.attributedStringValue.size().width
        #expect(view.time.stringValue == "8:50 AM")
        #expect(view.time.frame.minX - (view.name.frame.minX + nameWords) <= 9, "\(view.time.frame) after \(view.name.frame)")
        #expect(view.time.frame.minX - (view.name.frame.minX + nameWords) >= 6, "\(view.time.frame) after \(view.name.frame)")
        #expect(view.name.frame.width >= view.name.fittingSize.width, "the name is cut: \(view.name.frame)")
        #expect(abs(nameBaseline - timeBaseline) <= 0.5, "\(nameBaseline) against \(timeBaseline)")
        #expect(view.surface.frame.minX == 14)
        #expect(view.surface.frame.width == view.bounds.width - 28, "\(view.surface.frame) in \(view.bounds)")
        #expect(view.surface.layer?.cornerRadius == 10)
        #expect(SearchRowMetrics.bodyLineCount(long, width: 400) == 4)
        #expect(SearchRowMetrics.bodyLineCount("short", width: 400) == 1)
        #expect((matched.map { NSFontManager.shared.weight(of: $0) } ?? 0) > 5)
        #expect((plain.map { NSFontManager.shared.weight(of: $0) } ?? 9) <= 5)
        #expect(SearchWords.context(.room(name: "design-review", mark: .privateRoom)) == "design-review")
        #expect(SearchWords.context(.thread(roomName: "design-review", mark: .publicRoom)) == "Thread in \u{2068}#design-review\u{2069}")
        #expect(SearchWords.context(.direct(person: "Ava Chen")) == "Ava Chen")
        #expect(SearchWords.contextSymbol(.thread(roomName: "design-review", mark: .publicRoom)) == .textBubble)
        #expect(SearchWords.contextSymbol(.direct(person: "Ava Chen")) == .bubbleLeft)
    }

    /// A name or topic change the server found reads as the change, in the system row's italic meta type.
    @Test func roomNameChangeResultRendersAsSystemLine() {
        // Arrange
        let name = SearchMessageCard(
            hit: Self.hit("$n", "Budget 2027", kind: .roomNameChange), context: .room(name: "budget", mark: .publicRoom),
            sender: SearchSender(user: nil, name: "Alice"), time: "", onServer: true, marks: [])
        let topic = SearchMessageCard(
            hit: Self.hit("$t", "Q3 planning", kind: .roomTopicChange), context: .room(name: "budget", mark: .publicRoom),
            sender: SearchSender(user: nil, name: "Alice"), time: "", onServer: true, marks: [])

        // Act
        let nameBody = SearchMessageCardView.body(of: name)
        let topicBody = SearchMessageCardView.body(of: topic)
        let font = Self.font(of: nameBody, at: 0)

        // Assert
        #expect(nameBody.string == "\u{2068}Alice\u{2069} named the conversation “\u{2068}Budget 2027\u{2069}”")
        #expect(topicBody.string == "\u{2068}Alice\u{2069} changed the topic to “\u{2068}Q3 planning\u{2069}”")
        #expect(font?.fontDescriptor.symbolicTraits.contains(.italic) == true)
    }

    /// The results card is half the content area, clamped to 400 to 600 pt (532 pt in a 1440 pt window's 1108 pt
    /// content area), beside a chosen result's conversation; as Slack's, the results fill the content area alone until a
    /// result is chosen, and below 980 pt a chosen result replaces the results.
    @Test func searchResultsAreMasterDetailAndNarrowWindowsStack() {
        // Arrange
        let content: CGFloat = 1_108

        // Act
        let standard = SearchLayout.cardWidth(contentArea: content)
        let narrow = SearchLayout.cardWidth(contentArea: 700)
        let wide = SearchLayout.cardWidth(contentArea: 2_000)

        // Assert
        #expect(standard == 532)
        #expect(narrow == 400)
        #expect(wide == 600)
        #expect(SearchLayout.arrangement(windowWidth: 1_440, chosen: true) == .beside)
        #expect(SearchLayout.arrangement(windowWidth: 1_440, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 980, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 960, chosen: false) == .resultsOnly)
        #expect(SearchLayout.arrangement(windowWidth: 960, chosen: true) == .conversationOnly)
    }

    /// The scope chips sit in their own row under the hard edge, from the title's leading inset, as Slack's filter chips
    /// sit under its tabs (`search/021`); the tabs sit on the edge under the title; the title keeps its row to itself,
    /// so a long query is cut only by the card's edge, never by the chips.
    @Test func scopeChipsSitInTheirOwnRowUnderTheEdge() {
        // Arrange
        let header = SearchResultsHeaderView()
        header.frame = CGRect(x: 0, y: 0, width: 532, height: SearchResultsViewController.headerHeight)
        header.show(title: SearchWords.title(query: "field notes"), query: "field notes")
        header.showScope(conversation: SearchScopeName(name: "social", glyph: .number), scoped: false)

        // Act
        header.layoutSubtreeIfNeeded()
        let title = header.title.frame
        let scope = header.scope.frame
        let tabs = header.tabs.map(\.frame)
        let edge = header.edgeFrame

        // Assert
        #expect(scope.minX == title.minX, "\(scope) against \(title)")
        #expect(abs(scope.minY - (edge.maxY + 12)) < 0.01, "\(scope) against \(edge)")
        #expect(abs(SearchResultsViewController.headerHeight - (scope.maxY + 4)) < 0.01, "\(scope)")
        #expect(tabs.allSatisfy { $0.minY >= title.maxY && $0.maxY <= edge.minY }, "\(tabs) against \(title) and \(edge)")
        #expect(abs(title.maxX - (532 - 14)) < 0.01, "\(title)")
    }

    /// With a result open beside the results (`s4-search/results-chosen`), the results header's hard edge and the
    /// conversation header's tab hairline are one line across the two cards, as the cards' edges meet in Slack's split
    /// view (`search/021`): both end the same distance under the cards' tops.
    @Test func resultsEdgeLinesUpWithTheConversationHeadersHairline() throws {
        // Arrange
        let results = SearchResultsHeaderView()
        results.frame = CGRect(x: 0, y: 0, width: 532, height: SearchResultsViewController.headerHeight)
        let conversation = ConversationHeaderViewTests.header(showing: ConversationHeaderViewTests.room("!glass:example.org"))

        // Act
        results.layoutSubtreeIfNeeded()
        let hairline = try #require(Self.descendant(of: conversation, identifier: ShellIdentifier.headerHairline))
        let conversationEdge = hairline.convert(hairline.bounds, to: conversation)
        let resultsEdge = results.edgeFrame

        // Assert
        #expect(abs(resultsEdge.maxY - conversationEdge.maxY) < 0.01, "\(resultsEdge) against \(conversationEdge)")
        #expect(resultsEdge.height == conversationEdge.height, "\(resultsEdge) against \(conversationEdge)")
    }

    /// The first view under `view` with `identifier`, depth first.
    static func descendant(of view: NSView, identifier: NSUserInterfaceItemIdentifier) -> NSView? {
        for sub in view.subviews {
            if sub.identifier == identifier {
                return sub
            }
            if let found = descendant(of: sub, identifier: identifier) {
                return found
            }
        }
        return nil
    }

    /// A search that finds nothing reads Slack's "Nothing turned up" on every tab, with Slack's sentence under it in 15 pt
    /// on 22 pt lines, wrapped at Slack's 460 pt and centred (`states/070`), and without Slack's "Give feedback".
    @Test func emptyResultsReadSlacksNothingTurnedUp() {
        // Arrange
        let rows = SearchTab.allCases.map(SearchEmptyRowView.init(tab:))

        // Act
        for row in rows {
            row.frame = CGRect(x: 0, y: 0, width: 1_200, height: SearchRowMetrics.height(of: .empty(.all), width: 1_200))
            row.layoutSubtreeIfNeeded()
        }
        let row = rows[0]

        // Assert
        #expect(rows.map(\.title.stringValue) == Array(repeating: "Nothing turned up", count: 4))
        #expect(row.hint.stringValue == "You may want to try using different keywords, checking for typos, or adjusting filters.")
        #expect(!row.hint.stringValue.contains("feedback"))
        #expect(row.title.font?.pointSize == 17)
        #expect(row.hint.font?.pointSize == 15)
        #expect(row.hint.frame.width == 460, "\(row.hint.frame)")
        #expect(abs(row.hint.frame.midX - 600) <= 0.5, "\(row.hint.frame)")
        #expect(row.hint.frame.height == 44, "\(row.hint.frame)")
        #expect(row.title.frame.minY == SearchEmptyRowView.titleTop)
        #expect(row.hint.frame.maxY <= row.frame.height)
    }

    /// The results card's title is Slack's "Results for: field notes": the words in Regular, the query in Bold, no quotes.
    @Test func resultsTitleSetsTheQueryInBold() throws {
        // Arrange
        let header = SearchResultsHeaderView()

        // Act
        header.show(title: SearchWords.title(query: "field notes"), query: "field notes")
        let title = header.title.attributedStringValue
        let query = (title.string as NSString).range(of: "field notes")

        // Assert
        #expect(title.string.hasPrefix("Results for: "))
        #expect(!title.string.contains("“"))
        #expect(Self.font(of: title, at: 0)?.fontDescriptor.symbolicTraits.contains(.bold) == false)
        #expect(Self.font(of: title, at: query.location)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
    }

    /// The font of `text` at `offset`.
    static func font(of text: NSAttributedString, at offset: Int) -> NSFont? {
        text.fontAttributes(in: NSRange(location: offset, length: 1))[.font] as? NSFont
    }

    /// The controls under `view`, depth first.
    static func controls(in view: NSView) -> [NSControl] {
        view.subviews.flatMap { subview -> [NSControl] in
            (subview as? NSControl).map { [$0] } ?? controls(in: subview)
        }.filter { !($0 is NSTextField) }
    }
}

/// A search field cell mirrored as a right-to-left field's is: its clear button 6 pt in from the left end.
private final class ClearAtLeftSearchFieldCell: NSSearchFieldCell {
    /// The clear button, 16 pt, 6 pt in from the left end.
    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        NSRect(x: rect.minX + 6, y: rect.minY + ((rect.height - 16) / 2).rounded(), width: 16, height: 16)
    }
}

/// The suggestions panel as one frame shows it: whether it is hidden, its rows in order, and for each row its view, its
/// place and how many times it was configured.
@MainActor
struct PanelFrame {
    /// Whether the panel is hidden.
    let hidden: Bool
    /// The rows, in order, by what each is.
    let rows: [SearchSuggestionRowView.Key]
    /// Each row's view.
    let views: [SearchSuggestionRowView.Key: ObjectIdentifier]
    /// Each row's top.
    let tops: [SearchSuggestionRowView.Key: CGFloat]
    /// How many times each row's view was configured.
    let configured: [SearchSuggestionRowView.Key: Int]

    /// The frame `panel` shows now.
    init(_ panel: SearchSuggestionsView) {
        let shown = panel.rowViews
        hidden = panel.isHidden
        rows = shown.map(\.model.key)
        var views: [SearchSuggestionRowView.Key: ObjectIdentifier] = [:]
        var tops: [SearchSuggestionRowView.Key: CGFloat] = [:]
        var configured: [SearchSuggestionRowView.Key: Int] = [:]
        for row in shown {
            views[row.model.key] = ObjectIdentifier(row)
            tops[row.model.key] = row.frame.minY
            configured[row.model.key] = row.configurationCount
        }
        self.views = views
        self.tops = tops
        self.configured = configured
    }
}

/// People that answer at once: the known ones and the homeserver's, by text.
struct AnsweringPeople: SearchPeopleSource {
    /// The known people, by text.
    let knownPeople: [String: [SearchPerson]]
    /// The homeserver's people, by text.
    let directoryPeople: [String: [SearchPerson]]

    /// The known people of `text`.
    func known(matching text: String) async -> [SearchPerson] {
        knownPeople[text] ?? []
    }

    /// The homeserver's people of `text`.
    func directory(matching text: String) async -> [SearchPerson]? {
        directoryPeople[text] ?? []
    }
}

/// A describer whose conversation answers the test releases one by one, in the order it chooses.
actor GatedDescriber: SearchResultsDescribing {
    /// The texts asked for and not answered, with their waits.
    private var waiting: [String: CheckedContinuation<[SearchConversation], Never>] = [:]
    /// How many texts were asked for.
    private var asked = 0
    /// Waits for a number of asks.
    private var askWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    /// No listing.
    func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async -> SearchListing {
        .empty
    }

    /// Waits for the test's answer for `text`.
    func conversations(matching text: String) async -> [SearchConversation] {
        await withCheckedContinuation { continuation in
            waiting[text] = continuation
            asked += 1
            let ready = askWaiters.filter { $0.0 <= asked }
            askWaiters.removeAll { $0.0 <= asked }
            ready.forEach { $0.1.resume() }
        }
    }

    /// No recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        []
    }

    /// Returns once `count` texts were asked for.
    func waitForAsked(_ count: Int) async {
        guard asked < count else {
            return
        }
        await withCheckedContinuation { askWaiters.append((count, $0)) }
    }

    /// Answers `text` with `conversations`.
    func answer(_ text: String, with conversations: [SearchConversation]) {
        waiting.removeValue(forKey: text)?.resume(returning: conversations)
    }
}

/// A describer whose recents the test answers when it chooses, every ask so far at once (gaining focus may ask more than
/// once); it matches nothing.
actor GatedRecents: SearchResultsDescribing {
    /// The asks for the recents not answered yet.
    private var waiting: [CheckedContinuation<[SearchConversation], Never>] = []
    /// How many times the recents were asked for.
    private var asked = 0
    /// Waits for a number of asks.
    private var askWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    /// No listing.
    func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async -> SearchListing {
        .empty
    }

    /// No matches.
    func conversations(matching text: String) async -> [SearchConversation] {
        []
    }

    /// Waits for the test's answer, whatever cancels the asking task: a store read already running ends with its rows.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        await withCheckedContinuation { continuation in
            waiting.append(continuation)
            asked += 1
            let ready = askWaiters.filter { $0.0 <= asked }
            askWaiters.removeAll { $0.0 <= asked }
            ready.forEach { $0.1.resume() }
        }
    }

    /// Returns once the recents were asked for `count` times.
    func waitForAsked(_ count: Int) async {
        guard asked < count else {
            return
        }
        await withCheckedContinuation { askWaiters.append((count, $0)) }
    }

    /// Answers every ask of the recents so far with `conversations`.
    func answer(with conversations: [SearchConversation]) {
        let answered = waiting
        waiting = []
        answered.forEach { $0.resume(returning: conversations) }
    }
}

/// A describer that answers the recents at once with `recents` and matches nothing.
struct AnsweringRecents: SearchResultsDescribing {
    /// The recents it answers.
    let recents: [SearchConversation]

    /// No listing.
    func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async -> SearchListing {
        .empty
    }

    /// No matches.
    func conversations(matching text: String) async -> [SearchConversation] {
        []
    }

    /// The recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        recents
    }
}

/// The main-actor half of the per-keystroke conversation query's budget (3.6.2, BB 6.2): the field asks on each
/// keystroke from the main actor, and the describer's reads are `@concurrent`, so none of a read runs there.
@MainActor
struct SearchSuggestionIsolationTests {
    /// Three keystrokes ask three times, and every ask ran off the main thread.
    @Test func suggestionQueryDoesNoMainActorWork() async {
        // Arrange
        let (controller, window) = SearchSurfaceTests.field()
        let describer = ThreadRecordingDescriber()
        controller.describer = describer

        // Act
        for text in ["g", "gl", "gla"] {
            SearchSurfaceTests.type(text, into: controller)
        }
        await controller.settled()
        let asks = describer.asks
        window.close()

        // Assert
        #expect(asks.count == 3)
        #expect(asks.allSatisfy { !$0 })
    }
}

/// A describer recording, for each conversation query, whether it ran on the main thread.
final class ThreadRecordingDescriber: SearchResultsDescribing {
    /// For each ask, in order, whether it ran on the main thread.
    private let recorded = Mutex<[Bool]>([])

    /// The asks so far.
    var asks: [Bool] {
        recorded.withLock { $0 }
    }

    /// No listing.
    func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async -> SearchListing {
        .empty
    }

    /// Records the thread, matches nothing.
    func conversations(matching text: String) async -> [SearchConversation] {
        let main = Self.onMainThread()
        recorded.withLock { $0.append(main) }
        return []
    }

    /// No recents.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        []
    }

    /// Whether the calling thread is the main thread (read in a synchronous function, where Foundation allows it).
    nonisolated static func onMainThread() -> Bool {
        Thread.isMainThread
    }
}
