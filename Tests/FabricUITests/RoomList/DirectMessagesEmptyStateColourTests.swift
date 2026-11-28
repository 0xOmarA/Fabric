import AppKit
import FabricComponents
import FabricUI
import Testing

/// The empty Direct Messages list (V2N-2) draws its glyph, title and sentence in the DMs' own slate, resolved at draw
/// time as every role is (DESIGN.md 3.0): built in one appearance and left open while the window switches to the other,
/// its words and glyph take the new appearance's slate, where a colour resolved once kept the old one.
@MainActor
@Suite
struct DirectMessagesEmptyStateColourTests {
    /// The DMs' empty state built light and switched dark, and built dark and switched light, draws every word and the
    /// glyph in the DMs palette's colour of the appearance it ends in.
    @Test(arguments: [false, true])
    func theStateFollowsAnAppearanceSwitch(startsDark: Bool) {
        // Arrange
        let from = NSAppearance(named: startsDark ? .darkAqua : .aqua)!
        let to = NSAppearance(named: startsDark ? .aqua : .darkAqua)!
        let palette = SidebarPalette.directMessages(contrast: .standard)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.appearance = from
        let state = ListStateView(
            symbol: .bubbleLeft, title: "No Direct Messages", body: "Conversations with one person or a small group appear here.",
            appearance: DesignAppearance(from, contrast: .standard), palette: palette)
        window.contentView?.addSubview(state)

        // Act
        window.appearance = to
        let ended = DesignAppearance(to, contrast: .standard)
        let words = Self.views(in: state).compactMap { $0 as? NSTextField }.map { Self.words(of: $0, in: to) }
        let glyph = Self.views(in: state).compactMap { $0 as? NSImageView }.map { Self.srgb($0.contentTintColor, in: to) }

        // Assert
        #expect(words == [
            Self.srgb(palette.color(.listTextUnread, in: ended), in: to), Self.srgb(palette.color(.listMeta, in: ended), in: to),
        ])
        #expect(glyph == [Self.srgb(palette.color(.listMeta, in: ended), in: to)])
    }

    /// Every view under `view`, depth first.
    static func views(in view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + views(in: $0) }
    }

    /// The colour of `label`'s first word, drawn in `appearance`.
    static func words(of label: NSTextField, in appearance: NSAppearance) -> [Double] {
        srgb((try? AttributedString(label.attributedStringValue, including: \.appKit))?.runs.first?.appKit.foregroundColor, in: appearance)
    }

    /// `colour`'s sRGB numbers, rounded to bytes, as it draws in `appearance`; empty for no colour.
    static func srgb(_ colour: NSColor?, in appearance: NSAppearance) -> [Double] {
        var numbers: [Double] = []
        appearance.performAsCurrentDrawingAppearance {
            guard let rgb = colour?.usingColorSpace(.sRGB) else { return }
            numbers = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { ($0 * 255).rounded() }
        }
        return numbers
    }
}
