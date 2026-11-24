import AppKit
import FabricComponents
import Testing

/// The administration switch uses the same measured form row during the read and after confirmation.
@MainActor
struct AdministrationSwitchGalleryTests {
    /// Both supported widths show known and unknown values in the same switch slot.
    enum Variant: CaseIterable {
        /// The compact sheet before a status reply.
        case narrowPending
        /// The compact sheet after a status reply.
        case narrowConfirmed
        /// The regular sheet before a status reply.
        case regularPending
        /// The regular sheet after a status reply.
        case regularConfirmed

        /// The width presented to the shared row by the sheet.
        var width: CGFloat {
            let narrow = self == .narrowPending || self == .narrowConfirmed
            return narrow ? ServerAdministrationLayout.minimumWidth : ServerAdministrationLayout.preferredWidth
        }

        /// Whether the server has confirmed the value yet.
        var pending: Bool { self == .narrowPending || self == .regularPending }
    }

    /// The placeholder leaves the control slot intact and exposes no actionable false value.
    @Test(arguments: ComponentGalleryAppearance.allCases, Variant.allCases)
    func pendingAndConfirmedSwitchesShareAPlacement(appearance: ComponentGalleryAppearance, variant: Variant) throws {
        // Arrange
        let label = NSTextField(labelWithString: "Suspend Account")
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        let help = NSTextField(wrappingLabelWithString: "A suspended account can read but cannot send.")
        help.font = .systemFont(ofSize: 13)
        help.textColor = .secondaryLabelColor
        help.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let toggle = FormSwitchControl(palette: .init(on: .systemGreen, off: .controlBackgroundColor, edge: .separatorColor,
                                                       ink: .white, disabled: .windowBackgroundColor))
        toggle.state = .on
        let placeholder = AppKitChoiceRows.switchPlaceholder(label: "Reading Suspend Account…") { _ in .quaternaryLabelColor }
        let accessory: NSView = variant.pending ? placeholder : toggle
        let row = NSView()
        let surface = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(row)
        FormGalleryBackdrop.show(behind: surface, appearance: appearance)
        let inset = SheetShellMetrics.padding
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            row.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
        ])

        // Act
        AppKitChoiceRows.installSwitch(in: row, symbol: nil, title: label, help: help, toggle: accessory)
        let width = ServerAdministrationLayout.width(in: variant.width)
        let picture = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: 88), appearance: appearance) { _ in surface })
        try FrameGalleryPicture.write(picture, named: "administration-switch-\(appearance)-\(variant)")

        // Assert
        #expect(accessory.frame.size == FormSwitchControl.size)
        #expect(accessory.frame.maxX == width - 2 * inset)
        let description = help.convert(help.alignmentRect(forFrame: help.bounds), to: row)
        #expect(abs(description.maxX - (accessory.frame.minX - 12)) <= 1)
        #expect(description.height <= (width == ServerAdministrationLayout.preferredWidth ? 18 : 36))
        #expect(toggle.isDescendant(of: row) == !variant.pending)
        #expect(placeholder.isDescendant(of: row) == variant.pending)
        #expect(placeholder.accessibilityLabel() == "Reading Suspend Account…")
    }
}
