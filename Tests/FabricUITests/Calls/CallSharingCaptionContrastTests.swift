import CoreGraphics
import FabricUI
import Testing

/// The "Sharing Screen" caption over the shared picture (A52): its plate, the call pill's ink composited over the
/// brightest share there is (white), keeps the caption's white words at 4.5:1 or more in both appearances a call window
/// takes (it is dark, or dark with Increase Contrast, in either system appearance: `CallWindowFrame.darkAppearance`),
/// where the 35 % black plate it had left them at 2.39:1 over a bright window. Fails if the plate is made lighter.
struct CallSharingCaptionContrastTests {
    /// Each call window appearance's plate over white against the caption's ink.
    @Test(arguments: [DesignAppearance.dark, .highContrastDark])
    func theSharingCaptionStaysReadableOverABrightShare(_ appearance: DesignAppearance) {
        // Arrange
        let white = SRGBValue(red: 1, green: 1, blue: 1)
        let plate = FabricColor.resolved(.callPill, in: appearance)
        let ink = FabricColor.resolved(.glassLabel, in: appearance)

        // Act
        let contrast = ink.over(plate.over(white)).contrast(with: plate.over(white))

        // Assert
        #expect(contrast >= 4.5, "\(appearance): \(contrast)")
    }
}
