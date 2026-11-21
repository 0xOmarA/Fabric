import AppKit
@testable import FabricUI
import SwiftUI
import Testing

/// Hovering a Settings control changes nothing VoiceOver reads (the hover brief's rule; DESIGN 3.0): SwiftUI builds its
/// accessibility elements only while an assistive client asks for the enhanced interface, which this target turns on
/// (`DrawnTextReader.enable()`), so the check lives here and reads SwiftUI's own elements, as VoiceOver reaches them.
@MainActor
@Suite
struct SettingsHoverReadingTests {
    /// Every button keeps its role, its name and whether it is enabled while the pointer is over the first one, and the
    /// pointer did light that button (so the reading is taken in the hovered state, not at rest).
    @Test func hoverLeavesWhatVoiceOverReads() throws {
        // Arrange
        DrawnTextReader.enable()
        let cursor = PointerCursor()
        cursor.show = { _ in }
        let column = VStack(alignment: .leading, spacing: 20) {
            Button("Try Again") {}.buttonStyle(PrefsButtonStyle()).fixedSize()
            Button("Continue") {}.buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
            Button("Sign Out") {}.buttonStyle(PrefsButtonStyle()).fixedSize().disabled(true)
            FormSheet("Change Password", close: {}) { Text("Body") } footer: { EmptyView() }.frame(height: 120)
        }
        .padding(20).frame(width: 560, height: 360, alignment: .topLeading)
        let host = NSHostingView(rootView: column.environment(\.prefsPointerCursor, cursor))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let over = host.convert(CGPoint(x: 40, y: 38), to: nil)
        let region = try #require(Self.hoverRegion(in: host, at: over))
        let fill = CGPoint(x: 26, y: 38)
        let before = Self.reading(of: host)
        let restPixel = try Self.pixel(of: host, at: fill)

        // Act
        let event = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: over, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 0, pressure: 0))
        region.mouseEntered(with: event)
        region.mouseMoved(with: event)
        window.layoutIfNeeded()
        let hoveredPixel = try Self.pixel(of: host, at: fill)
        let during = Self.reading(of: host)
        window.close()

        // Assert
        #expect(hoveredPixel != restPixel, "the pointer did not light the button")
        #expect(["Try Again", "Continue", "Sign Out", "Close"].allSatisfy { title in before.contains { $0.contains("\"\(title)\"") } }, "\(before)")
        #expect(during == before)
    }

    /// The Settings tracking region under a point in the window.
    private static func hoverRegion(in view: NSView, at point: CGPoint) -> PrefsHoverView? {
        if let region = view as? PrefsHoverView, region.bounds.contains(region.convert(point, from: nil)) {
            return region
        }
        return view.subviews.lazy.compactMap { hoverRegion(in: $0, at: point) }.first
    }

    /// The role, name and enabled state of every element under `view`, in tree order.
    static func reading(of view: NSView) -> [String] {
        var found: [String] = []
        var pending: [(Any, Int)] = (view.accessibilityChildren() ?? []).map { ($0, 0) }
        while !pending.isEmpty {
            let (element, depth) = pending.removeFirst()
            guard let node = element as? NSObject, depth < 64 else {
                continue
            }
            let role = answer(of: node, "accessibilityRole") as? String ?? ""
            let label = answer(of: node, "accessibilityLabel") as? String ?? ""
            let enabled = answer(of: node, "isAccessibilityEnabled") as? Bool
            found.append("\(role) \"\(label)\" \(enabled.map(String.init) ?? "-")")
            pending.insert(contentsOf: (answer(of: node, "accessibilityChildren") as? [Any] ?? []).map { ($0, depth + 1) }, at: 0)
        }
        return found
    }

    /// What `node` answers for the accessibility message `key`, when it answers it.
    static func answer(of node: NSObject, _ key: String) -> Any? {
        node.responds(to: NSSelectorFromString(key)) ? node.value(forKey: key) : nil
    }

    /// The colour `view` (flipped) draws at `point`, in sRGB, 0 to 255.
    static func pixel(of view: NSView, at point: CGPoint) throws -> [CGFloat] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let colour = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.sRGB))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].map { ($0 * 255).rounded() }
    }
}
