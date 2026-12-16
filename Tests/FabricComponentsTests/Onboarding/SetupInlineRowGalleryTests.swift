import AppKit
import FabricComponents
import Testing

/// The secondary setup rows keep their native actions aligned and measured as the column changes size.
@MainActor
struct SetupInlineRowGalleryTests {
    /// The registration lead-in gives the action a line of its own in a narrow column.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func registrationKeepsTheLinkClearOfItsLead(_ appearance: ComponentGalleryAppearance, stacked: Bool) throws {
        // Arrange
        let lead = SetupFormLabel(text: NSAttributedString(string: "New to example.org?"), lines: 2)
        let button = NSButton(title: "Create Account…", target: nil, action: nil)
        let width: CGFloat = stacked ? 125 : 400
        let row = SetupInlineRows.registration(lead, link: button, width: width)

        // Act
        let pixels = try #require(render(row, width: width, appearance: appearance))
        try GalleryOutput.signIn.save(pixels, as: "registration-stacked-\(stacked)-\(appearance)")

        // Assert
        #expect(row.views.first === lead && row.views.last === button)
        if stacked {
            #expect(button.frame.minY == lead.frame.maxY)
            #expect(abs(button.frame.midX - width / 2) <= 0.5)
        } else {
            #expect(button.frame.minX - lead.frame.maxX == 2)
            #expect(button.frame.midY == lead.frame.midY)
        }
    }

    /// The consent checkbox and policy are independently reachable at the measured 4 pt gap.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func agreementKeepsThePolicyBesideTheCheckbox(_ appearance: ComponentGalleryAppearance, agreed: Bool) throws {
        // Arrange
        let checkbox = NSButton(checkboxWithTitle: "I agree to the", target: nil, action: nil)
        checkbox.state = agreed ? .on : .off
        let link = NSButton(title: "Terms of service", target: nil, action: nil)
        let row = SetupInlineRows.agreement(checkbox, link: link)

        // Act
        let pixels = try #require(render(row, width: 400, appearance: appearance))
        try GalleryOutput.signIn.save(pixels, as: "agreement-selected-\(agreed)-\(appearance)")

        // Assert
        #expect(row.views.first === checkbox && row.views.last === link)
        #expect(link.frame.minX - checkbox.frame.maxX == 4)
        #expect(checkbox.state == (agreed ? .on : .off))
        #expect(abs(link.frame.midY - checkbox.frame.midY) <= 0.5)
    }

    /// Draws the native parts in the row's measured frame without opening a window.
    private func render(_ row: SetupRow, width: CGFloat, appearance: ComponentGalleryAppearance) -> NSBitmapImageRep? {
        let frame = CGRect(x: 0, y: 0, width: width, height: row.height)
        let column = FlippedContainerView(frame: frame)
        let dark = appearance == .dark || appearance == .increasedDark
        column.wantsLayer = true
        column.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor
        row.views.forEach(column.addSubview)
        row.place(frame)
        return ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in column }
    }
}
