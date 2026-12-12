import AppKit
import FabricComponents
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricSearch
import Foundation
import Testing

@testable import FabricUI

/// The search field whose query's modifier clauses are drawn token-like (DESIGN.md 3.6.1, C63; Q9 to Q13): the text is
/// the query, character for character, whatever the drawing does. A stand-in tokenizer plays the query language's
/// parser (part F's `Sources/FabricSearch/Language`, not yet merged): every `name:value` clause of the modifiers is a
/// token, `@nobody` names no one.
@MainActor
@Suite(.serialized)
struct SearchTokenFieldTests {
    /// A resolver answer marks its own query without touching the user's draft or caret.
    @Test func unresolvedSearchResultMarksOnlyItsSubmittedQuery() throws {
        // Arrange
        let (field, editor, window) = try Self.editing()
        defer { window.close() }
        let controller = SearchFieldController(field: field)
        let query = "budget from:\"Unknown Person\" in:#design"
        let rejected = SearchUnresolvedFilter(modifier: .from, value: "\"Unknown Person\"", candidates: [])
        controller.show(text: query)
        let caret = editor.selectedRange()

        // Act
        controller.showUnresolved([rejected], in: query)
        let marked = field.tokens.map(\.kind)
        let original = field.currentText
        let markedCaret = editor.selectedRange()
        let correction = "budget from:\"Known Person\" in:#design"
        controller.show(text: correction)

        // Assert
        #expect(marked == [.notFound, .conversation])
        #expect(original == query && markedCaret == caret)
        #expect(field.tokens.map(\.kind) == [.person, .conversation])
        #expect(field.currentText == correction)
    }

    /// Late photos repaint the current editor token, including when two conversations have identical display text.
    @Test func theCurrentConversationOwnsTheFieldBadge() throws {
        // Arrange
        let gull = try SearchPersonPhotoTests.filterConversation("gull")
        let tern = try SearchPersonPhotoTests.filterConversation("tern")
        let gullURI = try #require(gull.photo)
        let ternURI = try #require(tern.photo)
        let cached = try RoomListAvatarTests.image()
        let late = try RoomListAvatarTests.image()
        let source = SearchPersonPhotoTests.LateAvatars()
        source.kept[gullURI] = cached
        let (field, editor, window) = try Self.editing()
        defer { window.close() }
        let controller = SearchFieldController(field: field)
        controller.avatars = source
        var feeds = SearchPanelFeeds()
        feeds.conversation = { room in [gull, tern].first { $0.room == room } }
        controller.driver.feeds = feeds
        controller.show(text: "notes in:\(gull.room.rawValue)")
        let shown = field.currentText
        let first = try #require(editor.tokenLayout.badges.values.first?.tiffRepresentation)

        // Act
        controller.show(text: "notes in:\(tern.room.rawValue)")
        let sameText = field.currentText == shown
        let fallback = editor.tokenLayout.badges.values.first?.tiffRepresentation
        let caret = editor.selectedRange()
        source.waiting.first { $0.uri == gullURI }?.deliver(cached)
        let afterStale = editor.tokenLayout.badges.values.first?.tiffRepresentation
        source.waiting.first { $0.uri == ternURI }?.deliver(late)
        let received = editor.tokenLayout.badges.values.first?.tiffRepresentation
        let afterCaret = editor.selectedRange()
        controller.clear()
        source.waiting.first { $0.uri == ternURI }?.deliver(late)

        // Assert
        #expect(source.waiting.map(\.uri) == [gullURI, ternURI])
        #expect(sameText)
        #expect(fallback != nil && fallback != first)
        #expect(afterStale == fallback)
        #expect(received == first)
        #expect(afterCaret == caret)
        #expect(editor.tokenLayout.badges.isEmpty)
        #expect(field.currentText.isEmpty)
    }

    /// The stand-in parser: each `from:`, `with:`, `in:`, `before:`, `after:`, `on:`, `during:`, `has:` or `is:` clause up to
    /// the next space, by its modifier's kind; a value of `@nobody` is not found.
    static func standIn(_ text: String) -> [SearchFieldToken] {
        let pattern = try? NSRegularExpression(pattern: "(?<![^\\s])(from|with|in|before|after|on|during|has|is):\\S+")
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return (pattern?.matches(in: text, range: whole) ?? []).map { match in
            let name = (text as NSString).substring(with: match.range(at: 1))
            let clause = (text as NSString).substring(with: match.range)
            let kind: SearchFieldTokenKind =
                if clause.hasSuffix(":@nobody") { .notFound } else {
                    switch name {
                    case "from", "with": .person
                    case "in": .conversation
                    case "before", "after", "on", "during": .date
                    default: .other
                    }
                }
            return SearchFieldToken(range: match.range, kind: kind)
        }
    }

    /// A field in a window kept off screen, editing with the stand-in parser, and its editor.
    static func editing(_ text: String = "") throws -> (BandSearchField, SearchTokenFieldEditor, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // The pixels are read in sRGB, as the roles are stated: a window in the display's profile hands them back
        // colour-matched (the fill #0B364B read as #1E455B on a Studio Display).
        window.colorSpace = .sRGB
        let field = BandSearchField()
        field.frame = CGRect(x: 20, y: 16, width: 400, height: 28)
        window.contentView?.addSubview(field)
        field.tokenizer = Self.standIn
        field.stringValue = text
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? SearchTokenFieldEditor, "the field did not edit with its own editor")
        return (field, editor, window)
    }

    /// Whether `colour` is within `tolerance` of `role` resolved in the field's appearance.
    static func isRole(_ colour: NSColor?, _ role: ColourRole, in field: NSView, tolerance: CGFloat = 0.002) -> Bool {
        var resolved: NSColor?
        field.effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = FabricColor.color(role).usingColorSpace(.sRGB)
        }
        guard let colour = colour?.usingColorSpace(.sRGB), let resolved else {
            return false
        }
        return abs(colour.redComponent - resolved.redComponent) <= tolerance && abs(colour.greenComponent - resolved.greenComponent) <= tolerance
            && abs(colour.blueComponent - resolved.blueComponent) <= tolerance
    }

    /// Whether the editor's text storage holds the token ink anywhere: it must not, the ink is the layout's alone.
    static func storageHoldsTokenInk(_ editor: SearchTokenFieldEditor, in field: NSView) throws -> Bool {
        let text = try AttributedString(editor.tokenStorage, including: \.appKit)
        return text.runs.contains { run in isRole(run.appKit.foregroundColor, .searchTokenText, in: field) }
    }

    /// What the field draws now, read from its pixels: for each token shape, whether its fill shows just inside its
    /// leading end and whether the token ink shows inside it.
    static func drawn(_ field: BandSearchField) -> [(fill: Bool, ink: Bool, seen: String)] {
        guard let grab = pixels(of: field), let grid = try? PixelGrid(grab.bitmap) else {
            return []
        }
        let appearance = DesignAppearance(field.effectiveAppearance)
        let fill = FabricColor.resolved(.searchTokenFill, in: appearance)
        let ink = FabricColor.resolved(.searchTokenText, in: appearance)
        // The measured 1× reference includes strokes at half coverage. Read the bitmap in sRGB and allow those
        // mixtures of fill and ink, while still requiring a stroke with a distinct colour from the fill.
        let strokes = (4...8).map { fill.mixed(toward: ink, by: CGFloat($0) / 8) }
        /// A pixel is within the tolerance of the intended opaque colour.
        func matches(_ pixel: SRGBValue, _ colour: SRGBValue) -> Bool {
            pixel.alpha > 0.95 && abs(pixel.red - colour.red) <= 0.08 && abs(pixel.green - colour.green) <= 0.08
                && abs(pixel.blue - colour.blue) <= 0.08
        }
        return field.tokenShapes.map { shape in
            var fills = 0
            var inks = 0
            var counts: [UInt32: Int] = [:]
            for x in stride(from: shape.minX + 0.25, to: shape.maxX, by: 0.5) {
                for y in stride(from: shape.minY + 0.25, to: shape.maxY, by: 0.5) {
                    let row = field.isFlipped ? y : field.bounds.height - y
                    let sampled = grid[x: Int(x * grab.scale), y: Int(row * grab.scale)]
                    counts[sampled.hex, default: 0] += 1
                    if matches(sampled, fill) {
                        fills += 1
                    } else if strokes.contains(where: { matches(sampled, $0) }) {
                        inks += 1
                    }
                }
            }
            let area = Int((shape.width * 2) * (shape.height * 2))
            let mode = counts.max { $0.value < $1.value }.map { String($0.key, radix: 16) } ?? "none"
            return (fills * 3 > area, inks > 0, "\(fills) fill and \(inks) ink pixels of \(area) in \(shape), most often \(mode)")
        }
    }

    /// The field's pixels now, in sRGB, and the bitmap's pixels per point.
    static func pixels(of field: NSView) -> (bitmap: NSBitmapImageRep, scale: CGFloat)? {
        field.layoutSubtreeIfNeeded()
        guard let bitmap = field.bitmapImageRepForCachingDisplay(in: field.bounds) else {
            return nil
        }
        field.cacheDisplay(in: field.bounds, to: bitmap)
        return (bitmap, CGFloat(bitmap.pixelsWide) / max(field.bounds.width, 1))
    }

    /// The colour of `bitmap` at `point` of the field (bottom-left origin, as `NSSearchField` is not flipped).
    static func colour(in grab: (bitmap: NSBitmapImageRep, scale: CGFloat), at point: CGPoint, height: CGFloat) -> NSColor? {
        let x = Int(point.x * grab.scale)
        let y = Int((height - point.y) * grab.scale)
        guard x >= 0, y >= 0, x < grab.bitmap.pixelsWide, y < grab.bitmap.pixelsHigh else {
            return nil
        }
        return grab.bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
    }

    /// Whether every token of `field` is drawn: its fill and its ink.
    static func allDrawn(_ field: BandSearchField) -> Bool {
        let drawn = drawn(field)
        return !drawn.isEmpty && drawn.allSatisfy { $0.fill && $0.ink }
    }

    /// Mistake caught: a field that edits with the window's shared editor (its TextKit 2 view, which takes no temporary
    /// attributes) draws no token; the field edits with its own TextKit 1 editor, and the editor's text is the field's.
    @Test func theFieldEditsWithItsOwnTextKitOneEditor() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("budget from:@ava")

        // Act
        let layout = editor.textLayoutManager

        // Assert
        #expect(layout == nil)
        #expect(editor.string == "budget from:@ava" && field.stringValue == editor.string)
        #expect(field.tokens == [SearchFieldToken(range: NSRange(location: 7, length: 9), kind: .person)])
        window.close()
    }

    /// Mistake caught: drawing that writes into the text (an attachment, a replaced clause, a colour in the storage). Typed
    /// one character at a time, the field's string is what was typed after every key, the tokens follow, and the editor's
    /// text storage holds the typing attributes alone: the token ink exists only as the layout's temporary attribute.
    @Test func theStringIsAlwaysWhatWasTyped() throws {
        // Arrange
        let typed = "budget from:@ava in:#design before:2026-11-01"
        let (field, editor, window) = try Self.editing()
        var differed: [String] = []

        // Act
        var sofar = ""
        for character in typed {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            sofar.append(character)
            if field.stringValue != sofar || editor.string != sofar {
                differed.append("\(sofar) read as \(field.stringValue)")
            }
        }
        let storageInk = try Self.storageHoldsTokenInk(editor, in: field)
        let kinds = field.tokens.map(\.kind)
        let drawn = Self.drawn(field)

        // Assert
        #expect(differed.isEmpty, "\(differed)")
        #expect(kinds == [.person, .conversation, .date])
        #expect(!storageInk, "the token ink was written into the text storage")
        #expect(field.tokens.map(\.range) == [NSRange(location: 7, length: 9), NSRange(location: 17, length: 10), NSRange(location: 28, length: 17)])
        #expect(drawn.count == 3 && drawn.allSatisfy { $0.fill && $0.ink }, "\(drawn)")
        window.close()
    }

    /// Mistake caught: a token treated as one object (an attachment, a range the caret jumps). The caret crosses
    /// `from:@ava` one letter per Right Arrow and selection grows one letter per Shift-Right inside it; copying part of
    /// the clause and pasting it (through a pasteboard of the test's own) does exactly what it does in a plain text field
    /// holding the same text: the same answers, the same text after.
    @Test func theCaretAndSelectionCrossATokenLikeText() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("a from:@ava b")
        let plainField = NSTextField(string: "a from:@ava b")
        plainField.frame = CGRect(x: 20, y: 0, width: 300, height: 16)
        window.contentView?.addSubview(plainField)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        var carets: [Int] = []

        // Act
        for _ in 0..<13 {
            editor.moveRight(nil)
            carets.append(editor.selectedRange().location)
        }
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        var selections: [Int] = []
        for _ in 0..<4 {
            editor.moveRightAndModifySelection(nil)
            selections.append(editor.selectedRange().length)
        }
        let token = Self.copyAndPaste(in: editor)
        let tokenText = field.stringValue
        window.makeFirstResponder(plainField)
        let plainEditor = try #require(plainField.currentEditor() as? NSTextView)
        plainEditor.setSelectedRange(NSRange(location: 4, length: 4))
        let plain = Self.copyAndPaste(in: plainEditor)
        let plainText = plainField.stringValue

        // Assert
        #expect(carets == Array(1...13))
        #expect(selections == [1, 2, 3, 4])
        #expect(token.copied == plain.copied && token.pasted == plain.pasted, "token field \(token), plain field \(plain)")
        #expect(tokenText == plainText, "token field \(tokenText), plain field \(plainText)")
        window.close()
    }

    /// Copies the selection of `editor` to a pasteboard of the test's own, puts the caret at the end and pastes it there:
    /// what the copy wrote and whether the paste took it.
    static func copyAndPaste(in editor: NSTextView) -> (copied: String?, pasted: Bool) {
        let board = NSPasteboard(name: NSPasteboard.Name("fabric.search-token-field.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        let wrote = editor.writeSelection(to: board, types: editor.writablePasteboardTypes)
        let copied = wrote ? board.string(forType: .string) : nil
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        let pasted = editor.readSelection(from: board)
        return (copied, pasted)
    }

    /// Mistake caught: drawing kept apart from the text (ranges stored once and not asked again). Deleting the clause takes
    /// its token away; undo brings the text back and its token with it, drawn at once; redo takes both away again.
    @Test func undoRestoresTheTextAndItsDrawingTogether() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("budget ")
        editor.setSelectedRange(NSRange(location: 7, length: 0))
        let undo = try #require(editor.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        editor.insertText("in:#design", replacementRange: editor.selectedRange())
        undo.endUndoGrouping()
        let typed = (field.tokens, Self.allDrawn(field))
        editor.breakUndoCoalescing()

        // Act
        undo.beginUndoGrouping()
        editor.setSelectedRange(NSRange(location: 7, length: 10))
        editor.deleteBackward(nil)
        undo.endUndoGrouping()
        let deleted = (field.stringValue, field.tokens, Self.drawn(field).count)
        undo.undo()
        let restoredSelection = editor.selectedRange()
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        let undone = (field.stringValue, field.tokens, Self.allDrawn(field))
        undo.redo()
        let redone = (field.stringValue, field.tokens)

        // Assert
        let token = [SearchFieldToken(range: NSRange(location: 7, length: 10), kind: .conversation)]
        #expect(typed.0 == token && typed.1)
        #expect(deleted.0 == "budget " && deleted.1.isEmpty && deleted.2 == 0)
        #expect(undone.0 == "budget in:#design" && undone.1 == token && undone.2)
        #expect(restoredSelection == NSRange(location: 7, length: 10), "undo selects the clause it restored, as in any text field")
        #expect(redone.0 == "budget " && redone.1.isEmpty)
        window.close()
    }

    /// Mistake caught: the drawing writing over the input method's marked text, or a parse of a text the marked text
    /// changed drawn out of range. Marked text typed inside `from:@ava` stays where it was typed and the tokens fit the
    /// text while it is marked; the field leaves the marked letters to the input method's own marking (the token's
    /// attributes go on the pieces of the clause outside it, `SearchTokenFieldEditor.pieces`); once the letter is
    /// committed the clause is one token again, drawn, and the text storage holds no token ink.
    @Test func markedTextInsideATokenDoesNotCorruptIt() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("x from:@ava")
        editor.setSelectedRange(NSRange(location: 9, length: 0))

        // Act
        editor.setMarkedText("ñ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = editor.markedRange()
        let whileMarked = (text: editor.string, value: field.stringValue, tokens: field.tokens)
        let pieces = SearchTokenFieldEditor.pieces(of: whileMarked.tokens.first?.range ?? NSRange(), outside: marked)
        editor.insertText("ñ", replacementRange: marked)
        let committed = (text: field.stringValue, tokens: field.tokens, drawn: Self.allDrawn(field), marked: editor.hasMarkedText())
        let storageInk = try Self.storageHoldsTokenInk(editor, in: field)

        // Assert
        #expect(marked == NSRange(location: 9, length: 1))
        #expect(whileMarked.text == "x from:@añva" && whileMarked.value == whileMarked.text)
        #expect(whileMarked.tokens.allSatisfy { NSMaxRange($0.range) <= (whileMarked.text as NSString).length })
        #expect(pieces == [NSRange(location: 2, length: 7), NSRange(location: 10, length: 2)], "\(pieces)")
        #expect(committed.text == "x from:@añva" && !committed.marked)
        #expect(committed.tokens == [SearchFieldToken(range: NSRange(location: 2, length: 10), kind: .person)] && committed.drawn)
        #expect(!storageInk)
        window.close()
    }

    /// Mistake caught: an assistive client handed the drawn form (an attachment's character, a chip's label). The field
    /// editor, the element VoiceOver reads while one types, gives the plain text as its value and the plain selection as
    /// its selected range and selected text.
    @Test func accessibilityReadsThePlainText() throws {
        // Arrange
        let (_, editor, window) = try Self.editing("budget from:@ava in:#design")
        editor.setSelectedRange(NSRange(location: 7, length: 9))
        let element = try #require(AccessibilityElement(editor))

        // Act
        let value = element.value
        let range = (element.attribute("AXSelectedTextRange") as? NSValue)?.rangeValue
        let selected = element.attribute("AXSelectedText") as? String

        // Assert
        #expect(value == "budget from:@ava in:#design")
        #expect(range == NSRange(location: 7, length: 9))
        #expect(selected == "from:@ava")
        window.close()
    }

    /// Both the resolved and unresolved token use the same readable fill at rest and during editing.
    @Test func idleAndEditingDrawTheTokensInOnePlace() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("budget from:@ava in:@nobody")
        editor.setSelectedRange(NSRange(location: 0, length: 0))

        // Act
        let editing = (shapes: field.tokenShapes, drawn: Self.drawn(field))
        window.makeFirstResponder(nil)
        let idle = (shapes: field.tokenShapes, drawn: Self.drawn(field), editor: field.currentEditor())

        // Assert
        #expect(field.tokens.map(\.kind) == [.person, .notFound])
        #expect(idle.editor == nil)
        #expect(editing.shapes.count == 2 && idle.shapes.count == 2, "\(editing.shapes) \(idle.shapes)")
        let close = zip(editing.shapes, idle.shapes).allSatisfy {
            abs($0.minX - $1.minX) <= 0.5 && abs($0.minY - $1.minY) <= 0.5 && abs($0.width - $1.width) <= 0.5
        }
        #expect(close, "editing \(editing.shapes), idle \(idle.shapes)")
        #expect(editing.drawn.allSatisfy { $0.fill && $0.ink } && idle.drawn.allSatisfy { $0.fill && $0.ink }, "\(editing.drawn) \(idle.drawn)")
        window.close()
    }

    /// A scope inserted by Find in Conversation generally precedes the words being searched for.
    @Test func anIdleQueryKeepsWordsAfterCollapsedScopes() throws {
        let scope = "in:#" + String(repeating: "quarterly-planning-", count: 4)
        let query = scope + " studio from:@avery closed"
        let (field, _, window) = try Self.editing(query)
        defer { window.close() }
        window.makeFirstResponder(window)
        field.setFrameSize(CGSize(width: 250, height: field.bounds.height))
        let idle = field.idleLayout(in: field.bounds)
        #expect(idle.storage.string == "studio closed  +2 filters")
        #expect(field.tokenShapes.isEmpty)
        #expect(field.stringValue == query)

        field.setFrameSize(CGSize(width: 170, height: field.bounds.height))
        #expect(field.idleLayout(in: field.bounds).storage.string.hasPrefix("studio closed"))
        window.makeFirstResponder(field)
        #expect(field.currentText == query)
    }

    /// The non-editable results prefix is optional when it would push the last letters out of view.
    @Test func shrinkingAResultsFieldMakesRoomForTheInsertionPoint() throws {
        let query = "in:#general closed"
        let (field, editor, window) = try Self.editing(query)
        defer { window.close() }
        field.idlePrefix = "Search: "
        field.editorShowsPrefix = true
        let caret = NSRange(location: query.utf16.count, length: 0)
        editor.setSelectedRange(caret)
        #expect(editor.leadOrigin != nil)
        field.setFrameSize(CGSize(width: 185, height: field.bounds.height))
        #expect(editor.leadOrigin == nil)
        #expect(editor.selectedRange() == caret)
        #expect(field.currentText == query)
        field.setFrameSize(CGSize(width: 400, height: field.bounds.height))
        #expect(editor.leadOrigin != nil)
        #expect(editor.selectedRange() == caret)
    }

    /// An overlong idle room token becomes a filter count while retaining the full query for its next edit.
    @Test(arguments: [214.0, 400.0], [false, true])
    func idleRoomTokenReservesTheClearButton(width: CGFloat, dark: Bool) throws {
        // Arrange
        let query = "budget in:#" + String(repeating: "quarterly-planning-", count: 12) + "rooms"
        let (field, _, window) = try Self.editing(query)
        defer { window.close() }
        field.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        field.setFrameSize(CGSize(width: width, height: field.bounds.height))
        window.makeFirstResponder(window)
        let cell = try #require(field.cell as? NSSearchFieldCell)
        let text = cell.searchTextRect(forBounds: field.bounds)

        // Act
        let idle = field.idleLayout(in: field.bounds)
        let truncated = idle.layout.truncatedGlyphRange(inLineFragmentForGlyphAt: 0)
        let idleShapes = field.tokenShapes
        let grab = try #require(Self.pixels(of: field))
        let clearPixels = stride(from: text.maxX + 1, to: field.bounds.maxX - 1, by: 0.5).flatMap { x in
            stride(from: field.bounds.minY + 1, to: field.bounds.maxY - 1, by: 1).map { y in
                Self.colour(in: grab, at: CGPoint(x: x, y: y), height: field.bounds.height)
            }
        }
        let idleQuery = field.currentText
        let wasIdle = field.currentEditor() == nil
        window.makeFirstResponder(field)

        // Assert
        #expect(truncated.location == NSNotFound)
        #expect(idleShapes.isEmpty)
        #expect(wasIdle)
        #expect(!clearPixels.contains { Self.isRole($0, .searchTokenFill, in: field, tolerance: 0.035) })
        #expect(idleQuery == query && field.currentText == query)
        #expect(idle.storage.string.contains("+1 filter"))
    }

    /// Mistake caught: an editor that shrinks to its text. Focused while empty, then given a query from outside the
    /// keyboard (as Find in Conversation writes its `in:` clause), the field's editor spans the field's text area and
    /// draws the query and its token; an editor left at the empty text's width drew nothing.
    @Test func aQueryWrittenIntoTheFocusedEmptyFieldIsDrawn() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("")
        let area = try #require((field.cell as? NSSearchFieldCell)?.searchTextRect(forBounds: field.bounds))

        // Act
        field.stringValue = "in:#design budget"
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let frame = editor.convert(editor.bounds, to: field)
        let drawn = Self.allDrawn(field)
        window.close()

        // Assert
        #expect(frame.width >= area.width, "the editor is \(frame.width) pt wide in a \(area.width) pt text area")
        #expect(field.tokens.map(\.kind) == [.conversation] && drawn)
    }

    /// Mistake caught: tokens drawn only after a keystroke. A value set from outside the keyboard while the field is
    /// edited (a recent search run again, a quick filter, Find in Conversation's `in:` clause) reaches the editor without
    /// a text change the field hears of; its tokens are drawn at once, with the selection left alone. Without it the
    /// clause showed as plain text until the next key.
    @Test func aValueSetWhileTheFieldIsEditedIsDrawnAtOnce() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("budget")
        let caret = NSRange(location: 6, length: 0)
        editor.setSelectedRange(caret)

        // Act
        field.stringValue = "from:@ava budget in:#design"
        let text = editor.string
        let selection = editor.selectedRange()
        let drawn = Self.allDrawn(field)
        let seen = Self.drawn(field).map(\.seen)
        window.close()

        // Assert
        #expect(text == "from:@ava budget in:#design")
        #expect(selection == caret)
        #expect(field.tokens.map(\.kind) == [.person, .conversation])
        #expect(drawn, "\(seen)")
    }

    /// Mistake caught: a fill that hugs the glyphs, or padding made by moving the text. The fill reaches 2 pt past the
    /// clause's glyphs on each side (Slack's chip, `search/016`): the strips beside the glyph bounds are fill, read in the
    /// middle rows (the fill's 3 pt corners round off the strips' tops and bottoms) and the inner 1.5 pt (the outer half
    /// point is the fill's anti-aliased edge); and every glyph and caret position is where it is with no token at all.
    @Test func theFillReachesTwoPointsPastTheGlyphsAndMovesNone() throws {
        // Arrange
        let text = "budget from:@ava later"
        let (field, editor, window) = try Self.editing(text)
        let (plainField, plainEditor, plainWindow) = try Self.editing(text)
        plainField.tokenizer = { _ in [] }
        for each in [editor, plainEditor] {
            each.setSelectedRange(NSRange(location: 0, length: 0))
        }

        // Act
        let shape = try #require(field.tokenShapes.first)
        let glyphs = shape.insetBy(dx: SearchTokenLook.sidePadding, dy: 0)
        let grab = try #require(Self.pixels(of: field))
        var strips = (leading: 0, trailing: 0, total: 0)
        for y in stride(from: shape.minY + SearchTokenLook.radius + 0.25, to: shape.maxY - SearchTokenLook.radius, by: 0.5) {
            for offset in stride(from: 0.25, to: SearchTokenLook.sidePadding - 0.4, by: 0.5) {
                strips.total += 1
                if Self.isRole(Self.colour(in: grab, at: CGPoint(x: glyphs.minX - offset, y: y), height: field.bounds.height), .searchTokenFill, in: field, tolerance: 0.08) {
                    strips.leading += 1
                }
                if Self.isRole(Self.colour(in: grab, at: CGPoint(x: glyphs.maxX + offset, y: y), height: field.bounds.height), .searchTokenFill, in: field, tolerance: 0.08) {
                    strips.trailing += 1
                }
            }
        }
        let count = (text as NSString).length
        let placed = (0..<count).map { editor.tokenLayout.boundingRect(forGlyphRange: NSRange(location: $0, length: 1), in: editor.tokenContainer) }
        let plainPlaced = (0..<count).map { plainEditor.tokenLayout.boundingRect(forGlyphRange: NSRange(location: $0, length: 1), in: plainEditor.tokenContainer) }
        let plainShapes = plainField.tokenShapes
        window.close()
        plainWindow.close()

        // Assert
        #expect(plainShapes.isEmpty)
        #expect(strips.leading * 10 >= strips.total * 9 && strips.trailing * 10 >= strips.total * 9, "\(strips)")
        #expect(placed == plainPlaced, "a glyph moved")
    }

    /// Mistake caught: the idle drawing (the cell's own, while a token shows) apart from the editor's. With the caret at
    /// the text's start, the field's pixels from the end of the first word to the end of the text are the same idle as
    /// edited: the words, the fills and their padding, the ink.
    @Test func idleDrawsTheTokensAsTheEditorDoes() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("budget from:@ava in:#design")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let shapes = field.tokenShapes
        let from = try #require(shapes.first).minX - 12
        let to = try #require(shapes.last).maxX
        let rows = (try #require(shapes.first).minY)..<(try #require(shapes.first).maxY)

        // Act
        let editing = try #require(Self.pixels(of: field))
        window.makeFirstResponder(nil)
        let idleEditor = field.currentEditor()
        let idle = try #require(Self.pixels(of: field))
        var compared = 0
        var differing = 0
        var fills = 0
        for x in stride(from: from, to: to, by: 0.5) {
            for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 0.5) {
                let a = Self.colour(in: editing, at: CGPoint(x: x, y: y), height: field.bounds.height)
                let b = Self.colour(in: idle, at: CGPoint(x: x, y: y), height: field.bounds.height)
                guard let a, let b else {
                    continue
                }
                compared += 1
                let gap = max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
                if gap > 0.1 {
                    differing += 1
                }
                if Self.isRole(b, .searchTokenFill, in: field, tolerance: 0.08) {
                    fills += 1
                }
            }
        }
        window.close()

        // Assert
        #expect(idleEditor == nil)
        #expect(compared > 1_000 && fills > compared / 3, "compared \(compared), fill \(fills)")
        #expect(differing * 100 <= compared, "\(differing) of \(compared) pixels differ between idle and editing")
    }

    /// While the results page shows, the field reads "Search: " before the query, idle or holding the keyboard with its
    /// suggestions closed, and its value stays the query: the idle line holds both, the editor starts the query after the
    /// prefix and gives the prefix's place back once the prefix goes.
    @Test func theResultsPrefixLeadsTheQueryWithoutJoiningIt() throws {
        // Arrange
        let (field, editor, window) = try Self.editing("reference")
        defer { window.close() }
        let start = editor.textContainerOrigin.x

        // Act
        field.idlePrefix = "Search: "
        field.editorShowsPrefix = true
        let shifted = editor.textContainerOrigin.x
        let lead = editor.leadOrigin
        window.makeFirstResponder(nil)
        let idle = field.idleLayout(in: field.bounds)
        let idleText = idle.storage.string
        withExtendedLifetime(idle.storage) {}
        let value = field.stringValue
        field.idlePrefix = ""
        window.makeFirstResponder(field)
        let restored = (field.currentEditor() as? SearchTokenFieldEditor)?.textContainerOrigin.x

        // Assert
        #expect(shifted > start && lead?.x == start + editor.tokenContainer.lineFragmentPadding, "\(start) \(shifted) \(String(describing: lead))")
        #expect(idleText == "Search: reference" && value == "reference", "\(idleText) \(value)")
        #expect(restored == start, "\(String(describing: restored))")
    }

    /// A long idle filter is summarized inside the toolbar and leaves Clear and Help unobscured.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [CGFloat(760), 1_680])
    func longIdleTokenStaysInsideTheSearchTextArea(appearance: NSAppearance.Name, width: CGFloat) throws {
        // Arrange
        let field = BandSearchField()
        let query = "in:#" + String(repeating: "long-room-name-", count: 16)
        field.tokenizer = { text in
            [SearchFieldToken(range: NSRange(location: 0, length: (text as NSString).length), kind: .conversation)]
        }
        let (band, window) = Self.band(field)
        defer { window.close() }
        let nativeAppearance = NSAppearance(named: appearance)
        band.appearance = nativeAppearance
        field.appearance = nativeAppearance
        band.windowWidth = width
        band.setFrameSize(CGSize(width: width, height: 28))

        // Act
        field.stringValue = query
        band.layoutSubtreeIfNeeded()
        let idle = field.idleLayout(in: field.bounds)
        let truncated = idle.layout.truncatedGlyphRange(inLineFragmentForGlyphAt: 0)
        withExtendedLifetime(idle.storage) {}
        let area = field.convert(idle.viewport, to: band)
        let fieldFrame = field.convert(field.bounds, to: band)
        let grab = try #require(Self.pixels(of: band))
        if let destination = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"] {
            let url = URL(fileURLWithPath: destination).appendingPathComponent("search-token-\(appearance.rawValue)-\(Int(width)).png")
            try #require(grab.bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
        let pixels = try PixelGrid(grab.bitmap)
        let fill = FabricColor.resolved(.searchTokenFill, in: DesignAppearance(bestMatch: appearance))
        let samples: [CGFloat] = [-3, 0, 3]
        func tokenFill(at x: CGFloat) -> Bool {
            samples.contains { delta in
                let pixelX = Int(x * grab.scale)
                let pixelY = Int((band.bounds.height - area.midY - delta) * grab.scale)
                return pixels[x: pixelX, y: pixelY].deltaE(to: fill) < 2
            }
        }
        let visible = stride(from: area.minX + 4, to: area.maxX - 4, by: 2).contains(where: tokenFill(at:))
        let leaked = stride(from: area.maxX + 1, to: min(fieldFrame.maxX + 8, band.bounds.maxX), by: 1).contains(where: tokenFill(at:))

        // Assert
        #expect(truncated.location == NSNotFound)
        #expect(idle.storage.string.contains("+1 filter"))
        #expect(!visible && !leaked)
        #expect(field.currentEditor() == nil && field.stringValue == query)
    }

    /// A band laid out in a deferred window.
    static func band(_ field: BandSearchField) -> (ToolbarBandView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        let band = ToolbarBandView(searchField: field)
        band.frame = CGRect(x: 0, y: 100, width: 1_440, height: 28)
        window.contentView?.addSubview(band)
        band.contentLeading = 332
        band.windowWidth = 1_440
        band.layoutSubtreeIfNeeded()
        return (band, window)
    }

    /// The mounted field fits the band and edits at the same inset as its placeholder, even while drawing tokens.
    @Test func dropsIntoTheToolbarBand() throws {
        // Arrange
        let field = BandSearchField()
        field.tokenizer = Self.standIn
        let (band, window) = Self.band(field)
        defer { window.close() }
        let cell = try #require(field.cell as? NSSearchFieldCell)
        let textFrame = cell.searchTextRect(forBounds: field.bounds)

        // Act
        window.makeFirstResponder(field)
        field.stringValue = "budget from:@ava"
        let editor = try #require(field.currentEditor() as? SearchTokenFieldEditor)
        let editorFrame = editor.convert(editor.bounds, to: field)
        let drawn = Self.allDrawn(field)

        // Assert
        #expect(band.searchField === field)
        let leading = ToolbarBandView.searchLeading(contentLeading: 332)
        let width = ToolbarBandView.searchWidth(leading: leading, windowWidth: 1_440)
        #expect(field.frame == CGRect(x: leading, y: 0, width: width, height: 28), "\(field.frame) for \(leading), \(width)")
        #expect(editorFrame.minX == textFrame.minX)
        #expect(field.tokens.count == 1 && drawn)
    }

    /// Tried as far as a test may: the system's toolbar search item (`NSSearchToolbarItem`, which DESIGN 3.6.1 names) in
    /// a window's toolbar keeps the token field it is given, its own cell and editor included. Whether the field then
    /// edits inside the toolbar is not shown here: AppKit puts toolbar items into a window only once the window is
    /// shown, and test windows are never shown on the owner's screen (a window built at once, not deferred, asks the
    /// window server for its device, which lint refuses in tests).
    @Test func theSystemToolbarSearchItemKeepsTheTokenField() throws {
        // Arrange
        let field = BandSearchField()
        field.tokenizer = Self.standIn
        let item = NSSearchToolbarItem(itemIdentifier: NSToolbarItem.Identifier("fabric.test.search"))
        let provider = OneItemToolbar(item: item)
        let toolbar = NSToolbar(identifier: "fabric.test.toolbar")
        toolbar.delegate = provider
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.toolbar = toolbar

        // Act
        item.searchField = field
        window.layoutIfNeeded()
        let kept = item.searchField === field
        let cell = item.searchField.cell is SearchTokenFieldCell
        let editor = (item.searchField.cell as? SearchTokenFieldCell)?.fieldEditor(for: item.searchField) === field.editor
        window.close()
        withExtendedLifetime(provider) {}

        // Assert
        #expect(kept && cell && editor)
    }

    /// The pieces of a token outside the text an input method is composing (the crash of 2026-11-17 02:02 died in this
    /// function, in a draft never committed, as the field took focus): with no marked text (`{NSNotFound, 0}`, what the
    /// editor holds whenever the field takes focus) a token that ends exactly at the text's end is drawn whole; marked
    /// text at, after, across and inside its end leaves the parts outside it. Each answer is checked by expectation, so a
    /// mistake in the guard or the arithmetic fails here as a wrong answer, never as a trap in the field's focus.
    @Test func piecesOfATokenAtTheTextsEndOutsideMarkedText() {
        // Arrange
        let text = "budget in:#design"
        let length = (text as NSString).length
        let token = NSRange(location: 7, length: length - 7)
        let none = NSRange(location: NSNotFound, length: 0)

        // Act
        let unmarked = SearchTokenFieldEditor.pieces(of: token, outside: none)
        let atEnd = SearchTokenFieldEditor.pieces(of: token, outside: NSRange(location: length - 3, length: 3))
        let afterEnd = SearchTokenFieldEditor.pieces(of: token, outside: NSRange(location: length, length: 2))
        let across = SearchTokenFieldEditor.pieces(of: token, outside: NSRange(location: 5, length: length - 5))
        let inside = SearchTokenFieldEditor.pieces(of: token, outside: NSRange(location: 9, length: 2))
        let emptyToken = SearchTokenFieldEditor.pieces(of: NSRange(location: length, length: 0), outside: none)

        // Assert
        #expect(NSMaxRange(token) == length)
        #expect(unmarked == [token], "no marked text: the token whole")
        #expect(atEnd == [NSRange(location: 7, length: length - 10)], "marked at the end: the part before it")
        #expect(afterEnd == [token], "marked just after the token: the token whole")
        #expect(across == [], "marked across the token: nothing of it")
        #expect(inside == [NSRange(location: 7, length: 2), NSRange(location: 11, length: length - 11)], "marked inside: the parts each side")
        #expect(emptyToken == [], "an empty range at the end: nothing")
    }

    /// Mistake caught: a stale parse (of a longer text) or overlapping ranges reaching the layout out of bounds. Ranges
    /// past the text's end, empty, or overlapping an earlier one are left out; the rest keep their order.
    @Test func onlyRangesThatFitTheTextAreDrawn() {
        // Arrange
        let tokens = [
            SearchFieldToken(range: NSRange(location: 10, length: 4), kind: .person), SearchFieldToken(range: NSRange(location: 0, length: 5), kind: .other),
            SearchFieldToken(range: NSRange(location: 3, length: 4), kind: .date), SearchFieldToken(range: NSRange(location: 18, length: 5), kind: .conversation),
            SearchFieldToken(range: NSRange(location: 6, length: 0), kind: .other),
        ]

        // Act
        let kept = SearchFieldToken.fitting(tokens, length: 20)

        // Assert
        #expect(kept.map(\.range) == [NSRange(location: 0, length: 5), NSRange(location: 10, length: 4)])
    }
}

/// A toolbar of one item, the item given.
@MainActor
private final class OneItemToolbar: NSObject, NSToolbarDelegate {
    /// The item.
    let item: NSToolbarItem

    /// A toolbar of `item`.
    init(item: NSToolbarItem) {
        self.item = item
    }

    /// The item, for its identifier.
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        itemIdentifier == item.itemIdentifier ? item : nil
    }

    /// The one item.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [item.itemIdentifier]
    }

    /// The one item.
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [item.itemIdentifier]
    }
}
