import AppKit
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The search field with its query's modifier clauses drawn token-like (DESIGN.md 3.6.1, C63), rendered light and dark:
/// idle with the placeholder, idle with one and with three tokens, focused with three tokens and the caret after them,
/// a clause that names no one (its dotted underline), and three tokens at the field's least width, which the narrow
/// window gives it (the text scrolls in the field). A stand-in tokenizer plays the query language's parser. And with no
/// token, the field draws exactly as today's band field does, idle and focused.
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

    /// A window holding `field` `width` wide with 12 pt round it, in `appearance`, never shown.
    static func window(holding field: NSSearchField, width: CGFloat, appearance: FabricTestHarness.DesignAppearance) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width + 24, height: 52), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        field.frame = CGRect(x: 12, y: 12, width: width, height: 28)
        window.contentView?.addSubview(field)
        return window
    }

    /// Every state, light and dark: the token field draws, and with no token the placeholder.
    @Test func tokenFieldRendersEveryState() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-token-field")
        let three = "budget from:@ava in:#design before:2026-11-01"
        let states: [(name: String, text: String, focused: Bool, width: CGFloat)] = [
            ("token-field-idle", "", false, Self.standardWidth),
            ("token-field-one-token", "budget from:@ava", false, Self.standardWidth),
            ("token-field-three-tokens", three, false, Self.standardWidth),
            ("token-field-focused-three-tokens", three, true, Self.standardWidth),
            ("token-field-not-found", "budget from:@nobody", false, Self.standardWidth),
            ("token-field-narrow-three-tokens", three, true, Self.narrowWidth),
        ]
        var outputs: [(String, RenderOutput, [CGRect])] = []

        // Act
        for state in states {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                let field = SearchTokenField()
                field.placeholderString = "Search all of example.org"
                field.tokenizer = Self.standIn
                field.stringValue = state.text
                let window = Self.window(holding: field, width: state.width, appearance: appearance)
                if state.focused {
                    window.makeFirstResponder(field)
                    (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: (state.text as NSString).length, length: 0))
                }
                let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
                let key = try RenderKey(surface: "c63", state: state.name, appearance: appearance, size: size)
                outputs.append((state.name, try WindowRenderer.render(window, RenderRequest(key: key), into: folder), field.tokenShapes))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == states.count * 2)
        let shapes = Dictionary(outputs.map { ($0.0, $0.2.count) }, uniquingKeysWith: { first, _ in first })
        #expect(shapes == [
            "token-field-idle": 0, "token-field-one-token": 1, "token-field-three-tokens": 3, "token-field-focused-three-tokens": 3,
            "token-field-not-found": 0, "token-field-narrow-three-tokens": 3,
        ])
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.1.png.path(percentEncoded: false)) })
    }

    /// Mistake caught: the token field's own editor or idle drawing placing the text apart from today's field. With text
    /// and no token, the token field's pixels equal the band field's, idle and focused, light and dark.
    @Test func withNoTokenTheFieldDrawsAsTodaysField() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "search-token-field")
        var differing: [String] = []

        // Act
        for focused in [false, true] {
            for appearance in [FabricTestHarness.DesignAppearance.light, .dark] {
                var pixels: [RenderPixels] = []
                for (index, field) in [BandSearchField(), SearchTokenField()].enumerated() {
                    field.stringValue = "budget review"
                    let window = Self.window(holding: field, width: Self.standardWidth, appearance: appearance)
                    if focused {
                        window.makeFirstResponder(field)
                        (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: 6, length: 0))
                    }
                    let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
                    let key = try RenderKey(
                        surface: "c63", state: "plain-\(index == 0 ? "band" : "token")-\(focused ? "focused" : "idle")", appearance: appearance, size: size)
                    pixels.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder).pixels)
                    window.close()
                }
                if pixels[0] != pixels[1] {
                    differing.append("\(focused ? "focused" : "idle") \(appearance)")
                }
            }
        }

        // Assert
        #expect(differing.isEmpty, "the token field draws plain text unlike today's field: \(differing)")
    }
}
