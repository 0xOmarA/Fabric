import AppKit
import FabricComponents
import FabricPresentation
import FabricUI
import Testing

/// The Settings adapter preserves the pane's count and security-dot roles.
@MainActor
struct CountBadgeAdapterTests {
    /// A stale palette, retained count, or automatic capping changes an existing Settings badge.
    @Test(arguments: DesignAppearance.allCases, [false, true])
    func settingsBadgesUseTheirExistingRoles(appearance: DesignAppearance, selected: Bool) throws {
        // Arrange
        let badge = SettingsCountBadgeView()
        badge.appearance = appearance.appearance
        let contrast = ContrastSetting(appearance)
        let selectionRole: ColourRole = .prefsNavSelectedText
        let sample = CGPoint(x: 2, y: 4)

        // Act
        badge.show(.count(1234), onSelectedRow: selected, contrast: contrast)
        let count = badge.digitsLabel.stringValue
        let countHasSymbol = badge.subviews.contains { $0 is NSImageView }
        let capsule = try PixelGrid(GalleryRenderer.bitmap(of: badge))
        badge.show(.dot, onSelectedRow: selected, contrast: contrast)
        let dot = try PixelGrid(GalleryRenderer.bitmap(of: badge))
        let dotText = badge.digitsLabel.stringValue
        let dotHasSymbol = badge.subviews.contains { $0 is NSImageView }
        badge.show(nil, onSelectedRow: selected, contrast: contrast)

        // Assert
        #expect(count == "1234" && capsule.height == 36)
        #expect(!countHasSymbol && !dotHasSymbol)
        #expect(dot.width == 16 && dot.height == 16 && dotText.isEmpty)
        #expect(capsule.colour(atPoint: CGPoint(x: 2, y: 9)).deltaE(to: FabricColor.resolved(selected ? selectionRole : .prefsNavSelected, in: appearance)) < 3)
        #expect(dot.colour(atPoint: sample).deltaE(to: FabricColor.resolved(selected ? selectionRole : .securityMark, in: appearance)) < 3)
        #expect(badge.isHidden && badge.fittingSize == .zero)
    }
}
