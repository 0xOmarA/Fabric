internal import AppKit
internal import FabricPresentation
internal import FabricUI
internal import Testing

/// Verifies the measured frames of the health row in both slots and every supported appearance.
@MainActor
struct HealthLineGeometryTests {
    /// A quiet line, a wrapped sentence, an action, a dismissible action and a determinate transfer.
    enum Variant: CaseIterable, Sendable {
        /// One line of background status.
        case quiet
        /// A long sentence that wraps in a narrow sidebar.
        case waiting
        /// A remedy that moves underneath a sentence when width is tight.
        case action
        /// A remedy with a separate close control.
        case dismissible
        /// A determinate progress track.
        case progress

        /// The health row drawn by the sidebar and overflow card.
        var line: HealthLine {
            switch self {
            case .quiet:
                HealthLine(glyph: .weather, text: "Offline")
            case .waiting:
                HealthLine(glyph: .waiting, text: "Your server is preparing your messages…")
            case .action:
                HealthLine(glyph: .attention, text: "Fabric can't notify you while it's closed", button: ("Open Login Items…", .fix(.openLoginItems)))
            case .dismissible:
                HealthLine(glyph: .attention, text: "This Mac isn't verified", button: ("Verify This Mac…", .fix(.verifyThisMac)), dismissal: .thisMacUnverified)
            case .progress:
                HealthLine.migration(fraction: 0.42)
            }
        }
    }

    /// A health row's two placement palettes in each of the four appearances.
    struct Placement: Sendable {
        /// The AppKit appearance and its contrast setting.
        let appearance: DesignAppearance
        /// The row's surrounding content.
        let palette: HealthLinePalette

        /// The appearance and placement combinations exercised offscreen.
        static let all = DesignAppearance.allCases.flatMap { appearance in
            [Placement(appearance: appearance, palette: .listPane), Placement(appearance: appearance, palette: .popover)]
        }
    }

    /// Catches a measured row ending before its content or a narrow action intersecting the sentence or close button.
    @Test(arguments: Variant.allCases, Placement.all)
    func galleryKeepsAllContentInsideTheReservedRow(_ variant: Variant, _ placement: Placement) throws {
        // Arrange
        let options = DisplayOptionsSource.fixed(DisplayOptions(contrast: ContrastSetting(placement.appearance), motion: .reduced))
        let row = HealthLineRowView(line: variant.line, palette: placement.palette, options: options, dismiss: { _ in }) { _ in }
        row.appearance = placement.appearance.appearance
        let widths: [CGFloat] = [600, 200, 260, 600]

        // Act
        let frames = widths.map { width in
            row.frame.size = NSSize(width: width, height: row.rowHeight(forWidth: width))
            row.layout()
            return (bounds: row.bounds, glyph: row.glyph.frame, label: row.label.frame, action: row.button?.frame, close: row.dismissButton?.frame)
        }

        // Assert
        #expect(frames.first?.bounds == frames.last?.bounds)
        #expect(frames.first?.glyph == frames.last?.glyph)
        #expect(frames.first?.label == frames.last?.label)
        #expect(frames.first?.action == frames.last?.action)
        #expect(row.accessibilityLabel() == variant.line.text)
        for frame in frames {
            #expect(frame.bounds.contains(frame.label) && frame.bounds.contains(frame.glyph))
            #expect(frame.label.minX == 42)
            if let action = frame.action {
                #expect(frame.bounds.contains(action))
                #expect(!frame.label.intersects(action))
                if frame.bounds.width == 200 {
                    #expect(action.minY == frame.label.maxY + 2)
                    #expect(action.maxY + 7 == frame.bounds.height)
                } else if frame.bounds.width == 600 {
                    #expect(action.maxX == frame.bounds.maxX - 16)
                }
                if let close = frame.close {
                    #expect(frame.bounds.contains(close))
                    #expect(close.maxX + 4 == action.minX)
                    #expect(!frame.label.intersects(close))
                }
            }
        }
        if variant == .progress {
            #expect(frames.allSatisfy { $0.bounds.height == 36 })
            let width = try #require(row.barTrackWidth)
            let fill = try #require(row.barFillWidth)
            #expect(abs(fill - width * 0.42) <= 1)
        } else {
            #expect(frames.first?.bounds.height == 28)
            #expect(row.barFillWidth == nil)
        }
    }
}
