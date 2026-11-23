import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Long Settings reviews scroll only their content. Short reviews continue to fit.
@MainActor
struct SheetReviewFitGalleryTests {
    /// A 740 pt body keeps the same pinned chrome as a 36 pt body.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsReviewCapsItsBodyAndStillFitsACompactOne(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let proposed = CGSize(width: 520, height: 640)
        let brief = NSHostingController(rootView: Self.review(bodyHeight: 36))
        let lengthy = NSHostingController(rootView: Self.review(bodyHeight: 740))
        brief.view.appearance = NSAppearance(named: appearance.appearance)
        lengthy.view.appearance = NSAppearance(named: appearance.appearance)

        // Act
        let short = brief.sizeThatFits(in: proposed)
        let long = lengthy.sizeThatFits(in: proposed)
        let draw = try #require(ComponentGallery.bitmap(size: long, appearance: appearance) { _ in lengthy.view })
        try FrameGalleryPicture.write(draw, named: "settings-review-\(appearance)-overflow")

        // Assert
        #expect(short.width == 520 && long.width == 520)
        #expect(long.height <= 560 && long.height - short.height == 344)
        #expect(draw.pixelsHigh == Int(long.height * 2))
    }

    /// Makes a shell with measurable heading, body and footer slots.
    private static func review(bodyHeight: CGFloat) -> some View {
        SheetShell("Review", size: .standard, bodyFit: .settingsReview) {
            Color.blue.frame(width: 80, height: 28)
        } close: {
            Color.gray.frame(width: 28, height: 28)
        } content: {
            Color.orange.frame(width: 60, height: bodyHeight)
        } footer: {
            Color.green.frame(width: 52, height: 28)
        }
    }
}
