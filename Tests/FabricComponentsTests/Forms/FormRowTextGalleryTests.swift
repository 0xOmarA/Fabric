import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Shows a Settings status and its available action at both fitted widths.
@MainActor
struct FormRowTextGalleryTests {
    /// The action stays reachable in both placements and follows the trailing edge in right-to-left forms.
    @Test(arguments: ComponentGalleryAppearance.allCases, PlacementSample.allCases)
    func statusKeepsItsActionWhenTheMeasureChanges(appearance: ComponentGalleryAppearance, sample: PlacementSample) throws {
        // Arrange
        _ = NSApplication.shared
        let status = NSView()
        let action = NSButton(title: "Clear Media Cache…", target: nil, action: nil)
        let width = sample.width
        let sentence = sample == .narrow ? "Remove local copies of shared videos and files to recover space on this device." : "Media cache uses 2 MB."
        let form = VStack(alignment: .leading, spacing: 12) {
            FormStatusAction(placement: sample == .below ? .below : .trailingWhenFits, action: NativeFormControl(size: CGSize(width: 154, height: 28), make: { action }, update: { _ in })) {
                FormReadingText(sentence, font: .systemFont(ofSize: 15), lineHeight: 22, ink: .primary)
                    .background(NativeFormControl(make: { status }, update: { _ in }))
            }
        }
        .frame(width: CGFloat(width))
        .padding(12)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.layoutDirection, sample == .rightToLeft ? .rightToLeft : .leftToRight)
        let root = NSHostingView(rootView: form)
        let size = root.fittingSize

        // Act
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try FrameGalleryPicture.write(picture, named: "form-status-\(appearance)-\(sample)")
        let label = status.convert(status.bounds, to: root)
        let button = action.convert(action.bounds, to: root)

        // Assert
        #expect(status.isDescendant(of: root) && action.isDescendant(of: root))
        #expect(button.width == 154 && button.height == 28)
        switch sample {
        case .inline:
            #expect(abs(button.midY - label.midY) < 2)
            #expect(abs(button.maxX - CGFloat(width + 12)) < 2)
            #expect(button.minX > label.maxX)
        case .rightToLeft:
            #expect(abs(button.midY - label.midY) < 2)
            #expect(abs(button.minX - 12) < 2)
            #expect(button.maxX < label.minX)
        case .below, .narrow:
            #expect(abs(button.minX - label.minX) < 2)
            #expect(!button.intersects(label) && abs(button.midY - label.midY) > 12)
        }
    }

    /// The explicit bottom placement and the width and direction variants of the fitted placement.
    nonisolated enum PlacementSample: CaseIterable, Equatable, Sendable {
        /// Standard Settings width.
        case inline
        /// A narrow row and longer help wrap around the same action.
        case narrow
        /// The caller explicitly puts the action underneath its description.
        case below
        /// Trailing is the opposite physical edge in right-to-left forms.
        case rightToLeft

        /// Gives the ordinary and constrained placements their respective measures.
        var width: Int { self == .narrow ? 280 : 496 }
    }
}
