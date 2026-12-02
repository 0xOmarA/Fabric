import AppKit
import FabricComponents
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The search field with its query's modifier clauses drawn token-like (DESIGN.md 3.6.1, C63), rendered light and dark:
/// idle with the placeholder, idle with one and with three tokens, editing with three tokens,
/// a clause that names no one (its dotted underline), and three tokens at the field's least width, which the narrow
/// window gives it (the text scrolls in the field). A stand-in tokenizer plays the query language's parser.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchTokenFieldRenders {
    /// The stand-in parser: each `name:value` clause of a modifier; a value of `@nobody` names no one.
    static func standIn(_ text: String) -> [SearchFieldToken] {
        let pattern = try? NSRegularExpression(pattern: "(?<![^\\s])(from|with|in|before|after|on|during|has|is):\\S+")
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return (pattern?.matches(in: text, range: whole) ?? []).map { match in
            let clause = (text as NSString).substring(with: match.range)
            let kind: SearchFieldTokenKind =
                clause.hasSuffix(":@nobody") ? .notFound : clause.hasPrefix("in:") ? .conversation : clause.hasPrefix("from:") ? .person : .date
            return SearchFieldToken(range: match.range, kind: kind)
        }
    }

    /// The field's width at 1440 pt with the list pane shown (`ToolbarBandView.searchWidth`), and its least, which the
    /// narrow window gives it.
    static let standardWidth = ToolbarBandView.searchWidth(leading: 332, windowWidth: 1_440)
    static let narrowWidth = ToolbarBandView.searchWidths.lowerBound

    /// A never-shown window holding `field` `width` wide with 12 pt around it, in the named appearance.
    static func window(holding field: BandSearchField, width: CGFloat, appearance: NSAppearance.Name) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width + 24, height: 52), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        field.frame = CGRect(x: 12, y: 12, width: width, height: 28)
        window.contentView?.addSubview(field)
        return window
    }

    /// The native field draws its tokens, plain query and placeholder in the supported appearances.
    /// An offscreen editor can be the first responder while its window remains inactive.
    @Test func tokenFieldRendersEveryState() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-token-field")
        let three = "budget from:@ava in:#design before:2026-11-01"
        let appearances: [(FabricTestHarness.DesignAppearance, DesignContrast, NSAppearance.Name)] = [
            (.light, .standard, .aqua), (.dark, .standard, .darkAqua),
            (.light, .high, .accessibilityHighContrastAqua), (.dark, .high, .accessibilityHighContrastDarkAqua),
        ]
        let states: [(name: String, text: String, focused: Bool, width: CGFloat)] = [
            ("token-field-idle", "", false, Self.standardWidth),
            ("token-field-locked", "", false, Self.standardWidth),
            ("plain-token-field-idle", "budget review", false, Self.standardWidth),
            ("plain-token-field-editing", "budget review", true, Self.standardWidth),
            ("token-field-one-token", "budget from:@ava", false, Self.standardWidth),
            ("token-field-three-tokens", three, false, Self.standardWidth),
            ("token-field-editing-three-tokens", three, true, Self.standardWidth),
            ("token-field-not-found", "budget from:@nobody", false, Self.standardWidth),
            ("token-field-editing-not-found", "budget from:@nobody", true, Self.standardWidth),
            ("token-field-narrow-three-tokens", three, true, Self.narrowWidth),
            ("token-field-narrow-idle", "budget from:@nobody in:#quarterly-planning-operations-and-reports:example.org is:unread", false, Self.narrowWidth),
        ]
        var outputs: [(name: String, render: RenderOutput, tokens: [CGRect], acceptsEditing: Bool, editing: Bool)] = []

        // Act
        for state in states {
            for (appearance, contrast, nativeAppearance) in appearances {
                let toolbar = MainToolbar()
                toolbar.isLocked = state.name == "token-field-locked"
                let field = toolbar.searchField
                field.placeholderString = "Search all of example.org"
                field.tokenizer = Self.standIn
                field.stringValue = state.text
                let window = Self.window(holding: field, width: state.width, appearance: nativeAppearance)
                if state.focused {
                    window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: (state.text as NSString).length, length: 0))
                }
                let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
                let key = try RenderKey(surface: "c63", state: state.name, appearance: appearance, contrast: contrast, size: size)
                let output = try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
                let editing = field.currentEditor().map { $0 === window.firstResponder } ?? false
                outputs.append((state.name, output, field.tokenShapes, field.isEnabled, editing))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == states.count * appearances.count)
        let expectedShapes: [String: Int] = [
            "token-field-idle": 0, "token-field-locked": 0, "plain-token-field-idle": 0, "plain-token-field-editing": 0,
            "token-field-one-token": 1, "token-field-three-tokens": 3, "token-field-editing-three-tokens": 3,
            "token-field-not-found": 1, "token-field-editing-not-found": 1, "token-field-narrow-three-tokens": 3,
            "token-field-narrow-idle": 0,
        ]
        #expect(outputs.allSatisfy { expectedShapes[$0.0] == $0.2.count })
        #expect(outputs.allSatisfy { $0.acceptsEditing == ($0.name != "token-field-locked") })
        let editing = Set(states.filter(\.focused).map(\.name))
        #expect(outputs.allSatisfy { $0.editing == editing.contains($0.name) })
        for (_, _, native) in appearances {
            let appearance = FabricUI.DesignAppearance(try #require(NSAppearance(named: native)))
            let fill = FabricColor.resolved(ColourRole.searchTokenFill, in: appearance)
            let ink = FabricColor.resolved(ColourRole.searchTokenText, in: appearance)
            #expect(ink.contrast(with: fill) >= 4.5)
        }
        let plain = outputs.filter { $0.0.hasPrefix("plain-") }
        #expect(plain.count == 2 * appearances.count)
        #expect(plain.allSatisfy { RenderedText.contains("budget review", in: $0.1.sidecar) })
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.1.png.path(percentEncoded: false)) })
    }
}
