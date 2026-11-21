import AppKit
import FabricComponents
import FabricUI
import SwiftUI
import Testing

/// The host adapter supplies the shipped Details and Preferences roles to the shared mark.
@MainActor
struct ChoiceMarkRoleTests {
    /// A swapped fill, a lost contrast setting or a mark using the other placement's size changes the render.
    @Test(arguments: DesignAppearance.allCases)
    func eachChoiceUsesItsPlacementRoles(appearance: DesignAppearance) throws {
        // Arrange
        let settings = FabricChoiceMark(kind: .checkbox, isOn: false, label: "Allow replies")
        let details = DetailsCheckbox(isOn: false, label: "Allow invitations")
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 36, height: 20), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        window.appearance = appearance.appearance
        details.frame.origin.x = 18
        window.contentView?.addSubview(settings)
        window.contentView?.addSubview(details)
        let contrast = ContrastSetting(appearance)

        // Act
        settings.show(isOn: true, label: "Allow replies", contrast: contrast)
        details.show(isOn: true, label: "Allow invitations", contrast: contrast)
        let selectedSettings = try PixelGrid(GalleryRenderer.bitmap(of: settings))
        let selectedDetails = try PixelGrid(GalleryRenderer.bitmap(of: details))
        let settingsFill = selectedSettings.colour(atPoint: CGPoint(x: 6.5, y: 2))
        let detailsFill = selectedDetails.colour(atPoint: CGPoint(x: 7, y: 2))

        // Assert
        #expect(selectedSettings.width == 26 && selectedSettings.height == 26)
        #expect(selectedDetails.width == 28 && selectedDetails.height == 28)
        #expect(settingsFill.deltaE(to: FabricColor.resolved(.prefsChoiceFill, in: appearance)) < 3)
        #expect(detailsFill.deltaE(to: FabricColor.resolved(.checkboxOn, in: appearance)) < 3)
    }

    /// A disabled Preferences row cannot change the binding through its hosted native control.
    @Test func disabledPreferenceDoesNotDispatchTheNativePress() throws {
        // Arrange
        var checked = false
        let choice = PrefsCheckboxRow(
            "Allow replies", isOn: Binding(get: { checked }, set: { checked = $0 }), placement: .inline
        ).disabled(true)
        let hosted = IncreaseContrastAndPrefsRowTests.host(choice, in: .light)
        defer { hosted.window.close() }
        let button = try #require(IncreaseContrastAndPrefsRowTests.descendants(of: hosted.view).compactMap { $0 as? FabricChoiceMark }.first)

        // Act
        button.performClick(nil)

        // Assert
        #expect(!button.isEnabled)
        #expect(button.state == .off)
        #expect(!checked)
    }
}
