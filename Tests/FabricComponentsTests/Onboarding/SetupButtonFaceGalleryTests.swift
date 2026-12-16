import AppKit
import FabricComponents
import Testing

/// The 44 pt setup action uses one plate for idle, disabled and running appearances.
@MainActor
struct SetupButtonFaceGalleryTests {
    /// A primary stays filled while occupied and reserves the title's square for the progress arc.
    @Test(arguments: ComponentGalleryAppearance.allCases, [SetupButtonFace.Activity.idle, .running, .held])
    func primaryKeepsItsBusyFace(_ appearance: ComponentGalleryAppearance, activity: SetupButtonFace.Activity) throws {
        // Arrange
        let button = NSButton(title: "Continue", target: nil, action: nil)
        button.isBordered = false
        button.wantsLayer = true
        let state = InteractionState(isEnabled: false, isHovered: true, isPressed: true)
        let size = CGSize(width: 400, height: SetupButtonMetrics.height)
        button.setFrameSize(size)

        // Act
        let look = SetupButtonFace.PrimaryLook(activity: activity, state: state)
        let font = NSFont.systemFont(ofSize: 18, weight: .bold)
        let dark = appearance == .dark || appearance == .increasedDark
        let normal = NSColor(srgbRed: 74 / 255, green: 21 / 255, blue: 75 / 255, alpha: 1)
        let disabled = dark ? NSColor(white: 0.3, alpha: 1) : NSColor(white: 0.87, alpha: 1)
        let ink: NSColor = look.usesPrimary || dark ? .white : .black
        let words = SetupButtonFace.title(look.showsTitle ? "Continue" : "", attributes: [.font: font, .foregroundColor: ink])
        SetupButtonFace.show(button, radius: SetupButtonMetrics.corner, fill: look.usesPrimary ? normal : disabled, title: words)
        if activity == .running {
            let spinner = ProgressArcView(side: ProgressArcView.TrackedSize.primary.side, variant: .tracked, animates: false, ink: { _ in .white })
            spinner.frame = SetupButtonMetrics.spinnerFrame(in: button.bounds)
            button.addSubview(spinner)
        }
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        try GalleryOutput.signIn.save(pixels, as: "primary-\(activity)-\(appearance)")
        let titleWasHidden = button.attributedTitle.string.isEmpty
        if activity == .running, let spinner = button.subviews.first(where: { $0 is ProgressArcView }) {
            spinner.removeFromSuperview()
            let retry = SetupButtonFace.title("Continue", attributes: [.font: font, .foregroundColor: NSColor.white])
            SetupButtonFace.show(button, radius: SetupButtonMetrics.corner, fill: normal, title: retry)
            let restored = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
            try GalleryOutput.signIn.save(restored, as: "primary-retry-\(appearance)")
        }

        // Assert
        #expect(button.frame.height == 44 && button.layer?.cornerRadius == 12)
        #expect(look.shade == 0 && look.usesPrimary == (activity != .idle))
        #expect(look.titleAlpha == (activity == .held ? 0.6 : 1))
        #expect(titleWasHidden == (activity == .running))
        #expect(button.attributedTitle.string == "Continue")
        #expect(SetupButtonMetrics.spinnerFrame(in: button.bounds) == CGRect(x: 190, y: 12, width: 20, height: 20))
    }

    /// Press takes precedence while hover and press have their measured amounts of darkening.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pressAndHoverUseTheirMeasuredShades(_ appearance: ComponentGalleryAppearance) {
        // Arrange
        let button = NSButton()
        button.appearance = NSAppearance(named: appearance.appearance)
        let rest = InteractionState()
        let hovered = InteractionState(isHovered: true)
        let pressed = InteractionState(isHovered: true, isPressed: true)

        // Act
        let shades = [rest, hovered, pressed].map(SetupButtonFace.shade)
        let title = SetupButtonFace.title("Continue with example.org", attributes: [.font: NSFont.systemFont(ofSize: 18)])
        let nativeWidth = SetupButtonFace.width(of: title)
        let nextToProvider = SetupButtonFace.width(of: title, image: 16, gap: 8)

        // Assert
        #expect(shades == [0, 0.12, 0.24])
        #expect(nextToProvider - nativeWidth == 24)
    }

    /// The measured hit area remains the size of the visible plate in each pointer state.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func quietActionPlateUsesOneHitFrame(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = CGRect(x: 10, y: 4, width: 60, height: 28)
        let footprint = SetupQuietActionMetrics.hitFrame(for: title)
        let plate = SetupQuietActionPlate()
        let button = NSButton(title: "Back", target: nil, action: nil)
        button.isBordered = false
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        button.attributedTitle = SetupButtonFace.title("Back", attributes: [.font: NSFont.boldSystemFont(ofSize: 15), .foregroundColor: ink])
        button.frame = footprint
        let margin: CGFloat = 8
        let paper = footprint.insetBy(dx: -margin, dy: -margin).size
        let root = NSView(frame: CGRect(origin: .zero, size: paper))
        root.wantsLayer = true
        root.layer?.backgroundColor = (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor
        let placed = footprint.offsetBy(dx: margin, dy: margin)
        plate.frame = placed
        button.frame = placed
        root.addSubview(plate)
        root.addSubview(button)
        let hover = ink.withAlphaComponent(0.12)
        let press = InteractionPlate.pressed.quietOverlayAlpha(0.12).map { ink.withAlphaComponent($0) }
        let fills: [(String, NSColor?)] = [("rest", nil), ("hover", hover), ("press", press)]

        // Act
        for (state, fill) in fills {
            plate.fill = fill
            let pixels = try #require(ComponentGallery.bitmap(size: paper, appearance: appearance) { _ in root })
            try GalleryOutput.signIn.save(pixels, as: "quiet-\(state)-\(appearance)")
        }

        // Assert
        #expect(footprint == CGRect(x: 0, y: 0, width: 80, height: 36))
        #expect(plate.frame == button.frame)
        #expect(root.hitTest(CGPoint(x: placed.minX + 5, y: placed.midY)) === button)
    }
}
