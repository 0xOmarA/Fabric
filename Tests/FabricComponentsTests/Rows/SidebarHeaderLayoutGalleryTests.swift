import AppKit
import CoreText
import FabricComponents
import Testing

/// The sidebar title and its native controls use the same measure in Home, a space and DMs.
@MainActor
struct SidebarHeaderLayoutGalleryTests {
    /// A whole-account, space-topic or DM header.
    nonisolated enum Placement: CaseIterable, Sendable {
        /// Home shows a chevron, Filter and New Message.
        case home
        /// A long space name leaves its topic and selected Filter visible.
        case space
        /// DMs retain the Unread switch and New Message.
        case people
        /// DMs use the full title when the pane has room.
        case peopleWide

        /// The title provided by the scope or view.
        var title: String {
            switch self {
            case .home: "example.org"
            case .space: "Library and evening study"
            case .people, .peopleWide: "Direct messages"
            }
        }

        /// DM headings keep the same controls at both widths.
        var isPeople: Bool { self == .people || self == .peopleWide }
    }

    /// Uses the app's bundled font files without adding a UI dependency to the gallery target.
    private static func bundledFace(_ face: String, size: CGFloat) throws -> NSFont {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appending(path: "Sources/FabricTextLayout/Resources/Fonts/\(face).ttf")
        let descriptors = try #require(CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])
        return CTFontCreateWithFontDescriptor(try #require(descriptors.first), size, nil) as NSFont
    }

    /// Paints the live switch's on-state in its measured control slot.
    private final class SwitchStamp: NSView {
        /// Resolved switch ink.
        private let ink: NSColor

        /// A switch stamp from its measured slot and current appearance.
        init(frame: CGRect, ink: NSColor) {
            self.ink = ink
            super.init(frame: frame)
        }

        /// Galleries create the stamp from code.
        required init?(coder: NSCoder) { nil }

        /// Uses the exact painter that the native switch calls.
        override func draw(_ dirtyRect: NSRect) {
            let knob = CGRect(x: bounds.maxX - 14, y: bounds.midY - 5.5, width: 11, height: 11)
            SidebarHeaderLayout.drawSwitch(in: bounds, knob: knob, isOn: true, off: ink, track: .systemIndigo, onKnob: .white)
        }
    }

    /// The switch at rest and held, off and on: held, its knob stretches 3 pt toward the middle (B-129).
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theSwitchStretchesItsKnobWhileHeld(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1))
        root.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
        let looks: [(on: Bool, held: Bool)] = [(false, false), (false, true), (true, false), (true, true)]
        let switches = looks.enumerated().map { index, look in
            let stamp = HeldSwitchStamp(on: look.on, held: look.held, ink: ink)
            stamp.frame = CGRect(x: 12 + CGFloat(index) * 46, y: 11, width: 32, height: 18)
            root.addSubview(stamp)
            return stamp
        }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: root.frame.size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-switch-held", appearance: appearance)
        let knob = CGRect(x: 3, y: 3.5, width: 11, height: 11)

        // Assert
        #expect(switches.count == 4)
        #expect(SidebarHeaderLayout.pressedKnob(knob, isOn: false) == CGRect(x: 3, y: 3.5, width: 14, height: 11))
        #expect(SidebarHeaderLayout.pressedKnob(knob, isOn: true) == CGRect(x: 0, y: 3.5, width: 14, height: 11))
    }

    /// A switch drawn by the native switch's painter, at rest or held.
    private final class HeldSwitchStamp: NSView {
        /// Whether the switch is on.
        private let on: Bool
        /// Whether it is held.
        private let held: Bool
        /// The off ink.
        private let ink: NSColor

        /// A stamp of one look.
        init(on: Bool, held: Bool, ink: NSColor) {
            self.on = on
            self.held = held
            self.ink = ink
            super.init(frame: .zero)
        }

        /// Galleries create the stamp from code.
        required init?(coder: NSCoder) { nil }

        /// The painter the native switch calls.
        override func draw(_ dirtyRect: NSRect) {
            let knob = SidebarHeaderLayout.switchKnobFrame(in: bounds, isOn: on)
            SidebarHeaderLayout.drawSwitch(in: bounds, knob: knob, isOn: on, off: ink, track: .systemIndigo, onKnob: .white, pressed: held)
        }
    }
}
