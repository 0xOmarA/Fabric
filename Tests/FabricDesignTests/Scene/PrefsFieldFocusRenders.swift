import AppKit
import SwiftUI
import Testing

@testable import FabricUI

/// Settings' inputs draw Slack's focus edge (`SlackFocus`: a 1 pt `link` edge) while their field has the keyboard, from
/// the moment the caret arrives, and lose it when the keyboard leaves: the recovery passphrase fields took the caret and
/// the typing with no edge, as their focus state never heard the field.
@MainActor
@Suite
struct PrefsFieldFocusRenders {
    /// The inputs: the secure input (Set Up Recovery's passphrase), the one-line input and the text area.
    nonisolated static let kinds = ["secure", "line", "area"]

    /// At rest no edge; with the keyboard, before anything is typed, the edge; with the keyboard given to another field,
    /// no edge again.
    @Test(arguments: kinds)
    func theEdgeFollowsTheKeyboard(kind: String) async throws {
        // Arrange
        let text = Box()
        let binding = Binding(get: { text.value }, set: { text.value = $0 })
        let input = switch kind {
        case "secure": AnyView(PrefsSecureInput("Passphrase", text: binding))
        case "line": AnyView(PrefsTextInput("Name", text: binding))
        default: AnyView(PrefsTextArea("Keywords", text: binding))
        }
        let host = NSHostingView(rootView: input.frame(width: 280))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 140), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 140))
        window.contentView = content
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
        content.addSubview(other)
        content.addSubview(host)
        host.frame = NSRect(x: 40, y: 50, width: 280, height: host.fittingSize.height)
        content.layoutSubtreeIfNeeded()
        let field = try #require(Self.field(in: host))

        // Act
        let resting = try await Self.edgePixels(around: field, in: content, window: window)
        _ = window.makeFirstResponder(field)
        let keyboard = try await Self.edgePixels(around: field, in: content, window: window)
        _ = window.makeFirstResponder(other)
        let left = try await Self.edgePixels(around: field, in: content, window: window)

        // Assert
        #expect(resting == 0, "\(kind) at rest: \(resting)")
        #expect(keyboard > 40, "\(kind) with the keyboard: \(keyboard)")
        #expect(left == 0, "\(kind) after the keyboard left: \(left)")
    }

    /// How many pixels of the chrome around `field`, outside the field itself (whose selection may be blue), are the
    /// focus edge's blue, after SwiftUI drew its updates.
    static func edgePixels(around field: NSTextField, in content: NSView, window: NSWindow) async throws -> Int {
        for _ in 0..<3 {
            await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { turn.resume() }
            }
        }
        WindowRenderer.settle(window, content)
        let bitmap = try WindowRenderer.snapshot(content, scale: 2)
        let frame = content.convert(field.bounds, from: field)
        let band = frame.insetBy(dx: -18, dy: -16)
        let inside = frame.insetBy(dx: -3, dy: -3)
        var count = 0
        for x in stride(from: band.minX, to: band.maxX, by: 0.5) {
            for y in stride(from: band.minY, to: band.maxY, by: 0.5) where !inside.contains(CGPoint(x: x, y: y)) {
                let row = content.isFlipped ? y : content.bounds.height - y
                guard let colour = bitmap.colorAt(x: Int(x * 2), y: Int(row * 2))?.usingColorSpace(.deviceRGB) else {
                    continue
                }
                if colour.blueComponent - colour.redComponent > 0.25 {
                    count += 1
                }
            }
        }
        return count
    }

    /// The first editable text field under `view`.
    static func field(in view: NSView) -> NSTextField? {
        for subview in view.subviews {
            if let field = subview as? NSTextField, field.isEditable {
                return field
            }
            if let found = field(in: subview) {
                return found
            }
        }
        return nil
    }

    /// The input's text, kept outside the view.
    @MainActor final class Box {
        /// The text.
        var value = ""
    }
}
