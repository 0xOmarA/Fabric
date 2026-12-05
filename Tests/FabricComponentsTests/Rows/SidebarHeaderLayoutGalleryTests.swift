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

    /// The control rectangles never lose their spacing to the scope title at a narrow measure.
    @Test(arguments: Placement.allCases, ComponentGalleryAppearance.allCases)
    func headingsKeepTheirNativeHitRegions(placement: Placement, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: placement == .peopleWide ? 340 : 200, height: placement == .space ? 62 : 46)
        let dark = appearance == .dark || appearance == .increasedDark
        let base = dark ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.96, alpha: 1)
        let ink: NSColor = dark ? .white : .black
        let font = try Self.bundledFace("Lato-Black", size: 18)
        let meta = try Self.bundledFace("Lato-Regular", size: 12.5)
        let unreadFont = try Self.bundledFace("Lato-Bold", size: 12)
        let header = ActivityCardField(fill: base)
        let title = NSTextField(labelWithString: placement.title)
        let topic = NSTextField(labelWithString: placement == .space ? "Main room and reading group" : "")
        let caption = NSTextField(labelWithString: "Unread")
        let chevron = ClickThroughImageView()
        let style = SidebarHeaderLayout.Style(
            title: [.font: font, .foregroundColor: ink], topic: (meta, ink), unread: (unreadFont, ink),
            chevron: (NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil), ink))
        let full = style.formattedTitle(placement.title)
        let compact = style.formattedTitle("DMs")
        style.apply(title: full, name: title, topic: topic, unread: caption, chevron: chevron)
        for label in [title, topic, caption] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.sizeToFit()
        }
        let anchor = SidebarHeaderLayout.Metrics(leading: 20, trailing: 12, baseline: 31, button: CGSize(width: 26, height: 24))
        let buttonSizes = placement.isPeople ? 1 : 2
        if placement.isPeople {
            title.cell?.setAccessibilityValue(full.string)
        }

        // Act
        let fullName = SidebarHeaderLayout.measureName(full, in: title, ascent: font.ascender)
        let compactName = placement.isPeople ? SidebarHeaderLayout.measureName(compact, in: title, ascent: font.ascender) : nil
        let frames = SidebarHeaderLayout.frames(
            width: size.width, metrics: anchor, name: fullName, compactName: compactName,
            topic: .init(size: topic.frame.size, ascent: meta.ascender), buttons: buttonSizes,
            chevron: placement.isPeople ? nil : chevron.image?.size,
            unread: placement.isPeople ? (caption.frame.size, SidebarHeaderLayout.switchSize) : nil)
        title.attributedStringValue = frames.usesCompactName ? compact : full
        title.frame = frames.name
        header.addSubview(title)
        if placement == .space {
            topic.frame = frames.topic
            header.addSubview(topic)
        }
        if let frame = frames.chevron {
            chevron.frame = frame
            header.addSubview(chevron)
        }
        for (index, frame) in frames.buttons.enumerated() {
            let icon = NSImageView(image: NSImage(systemSymbolName: index == 0 ? "square.and.pencil" : "line.3.horizontal.decrease", accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = ink
            icon.frame = frame
            header.addSubview(icon)
        }
        if let toggle = frames.unread {
            caption.frame = toggle.caption
            header.addSubview(caption)
            header.addSubview(SwitchStamp(frame: toggle.control, ink: ink))
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in header })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-header-\(placement)", appearance: appearance)

        // Assert
        #expect(title.frame.minX == 18)
        #expect(frames.buttons.first?.maxX == size.width - 12)
        #expect(frames.buttons.count == buttonSizes)
        if let toggle = frames.unread, let compose = frames.buttons.first {
            #expect(compose.minX - toggle.control.maxX == 12)
            #expect(toggle.caption.minX - title.frame.maxX >= 8)
            #expect(!frames.truncated)
            #expect(title.stringValue == (placement == .people ? "DMs" : "Direct messages"))
            #expect(title.cell?.accessibilityValue() as? String == full.string)
        } else {
            let menu = try #require(frames.menu)
            let arrow = try #require(frames.chevron)
            #expect(menu.contains(arrow) && menu.maxX < (frames.buttons.last?.minX ?? size.width))
            #expect(arrow.minX - title.frame.maxX == 5.5)
        }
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
