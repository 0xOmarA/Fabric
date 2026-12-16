import AppKit
import FabricComponents
import Testing

/// The Unread switch used in the sidebar header.
@MainActor
struct SidebarHeaderLayoutGalleryTests {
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
    private final class HeldSwitchStamp: ProgrammaticView {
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

        /// The painter the native switch calls.
        override func draw(_ dirtyRect: NSRect) {
            let knob = SidebarHeaderLayout.switchKnobFrame(in: bounds, isOn: on)
            SidebarHeaderLayout.drawSwitch(in: bounds, knob: knob, isOn: on, off: ink, track: .systemIndigo, onKnob: .white, pressed: held)
        }
    }
}
