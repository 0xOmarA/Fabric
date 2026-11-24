package import AppKit

/// The sign-in and onboarding action faces measured in DESIGN 3.22.2 and 3.23.
nonisolated package enum SetupButtonMetrics {
    /// A native action with one line of title text.
    package static let height: CGFloat = 44
    /// The sign-in action's continuous corner.
    package static let corner: CGFloat = 12
    /// The onboarding action's continuous corner.
    package static let stepCorner: CGFloat = 8
    /// The thin, outlined step action.
    package static let stepEdge: CGFloat = 1
    /// The outlined provider method.
    package static let methodEdge: CGFloat = 2
    /// The edge clearance for a method title and image.
    package static let methodInset: CGFloat = 12
    /// The compact recovery file actions use the outlined Settings action height.
    package static let recoveryActionHeight = SettingsButtonGeometry.textHeight
    /// Their title is the small native action's bold text.
    package static let recoveryActionTitle: CGFloat = 14
    /// The additional height above and below a wrapped method title.
    package static let wrappedPadding: CGFloat = 11
    /// The gap around a titled onboarding secondary action.
    package static let stepPadding: CGFloat = 16
    /// The gap around a titled onboarding primary action.
    package static let stepPrimaryPadding: CGFloat = 30
    /// The onboarding primary's minimum measure.
    package static let stepPrimaryWidth: CGFloat = 200
    /// The Slack progress arc in a busy primary.
    package static let spinnerSide = ProgressArcView.TrackedSize.primary.side
    /// The picture and symbol sizes beside a method title.
    package static let pictureSide: CGFloat = 18
    /// The native symbol's point size in the picture slot.
    package static let glyphPointSize: CGFloat = 17
    /// The space after a non-server method image.
    package static let pictureGap: CGFloat = 10
    /// The shared descending title choices as available space shrinks.
    package static let titleSizes: [CGFloat] = [18, 17, 16, 15, 14]
    /// Black over the primary for hover and pressing.
    package static let shade = (hovered: CGFloat(0.12), pressed: CGFloat(0.24))
    /// The title's retained ink while another request runs.
    package static let heldAlpha: CGFloat = 0.6
    /// A disabled secondary method's retained ink.
    package static let disabledMethodAlpha: CGFloat = 0.45

    /// The busy mark occupies its own fixed square at the centre of the plate.
    package static func spinnerFrame(in bounds: CGRect) -> CGRect {
        CGRect(x: (bounds.midX - spinnerSide / 2).rounded(), y: (bounds.midY - spinnerSide / 2).rounded(), width: spinnerSide, height: spinnerSide)
    }
}

/// Resolves the setup action states through the same plate and native title APIs other controls use.
@MainActor
package enum SetupButtonFace {
    /// Which of the page's requests occupies its main action.
    nonisolated package enum Activity: Sendable, Equatable {
        /// No request is running.
        case idle
        /// This action is running and displays its progress mark.
        case running
        /// Another action holds this one while it finishes.
        case held
    }

    /// Which fill family, contrast calculation and opacity apply to the primary.
    package struct PrimaryLook {
        /// Disabled actions at rest display the secondary fill.
        package let usesPrimary: Bool
        /// The title gives up its place to the spinner during the action's own request.
        package let showsTitle: Bool
        /// Title alpha for the busy action's resting label.
        package let titleAlpha: CGFloat
        /// Black mixed over the current primary.
        package let shade: CGFloat

        /// Selects the visual state without changing the button's native target or its enablement.
        package init(activity: Activity, state: InteractionState) {
            usesPrimary = state.isEnabled || activity != .idle
            showsTitle = activity != .running
            titleAlpha = activity == .held ? SetupButtonMetrics.heldAlpha : 1
            shade = activity == .idle ? SetupButtonFace.shade(state) : 0
        }
    }

    /// Controls whether the outlined action shows its hover role or the prominent action shows its primary shade.
    package static func shade(_ state: InteractionState) -> CGFloat {
        switch ButtonFaceState(interaction: state) {
        case .hovered: SetupButtonMetrics.shade.hovered
        case .pressed: SetupButtonMetrics.shade.pressed
        case .rest: 0
        }
    }

    /// Paints a native action from prepared text, icon and current colour roles.
    package static func show(
        _ button: NSButton, radius: CGFloat, fill: NSColor?, title: NSAttributedString, ink: NSColor? = nil, image: NSImage? = nil
    ) {
        InteractionTreatmentLayer.placeFace(on: button.layer, geometry: InteractionGeometry(radius: radius, continuous: true), fill: fill)
        button.attributedTitle = title
        button.contentTintColor = ink
        button.image = image
    }

    /// The title as AppKit draws it using its prepared font and paragraph.
    package static func title(_ text: String, attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes)
    }

    /// Measures a method title, icon and gap on the same native line used for its display.
    package static func width(of title: NSAttributedString, image: CGFloat? = nil, gap: CGFloat = 0) -> CGFloat {
        title.size().width.rounded(.up) + (image.map { $0 + gap } ?? 0)
    }

    /// Measures a title that must wrap and returns its full height with the shared method clearance.
    package static func titleHeight(of title: NSAttributedString, width: CGFloat) -> CGFloat {
        let text = title.boundingRect(
            with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return text.height.rounded(.up)
    }

    /// Pads a decorative method image by the measured gap before the button's native title.
    package static func spaced(_ image: NSImage, gap: CGFloat) -> NSImage {
        let size = NSSize(width: image.size.width + gap, height: image.size.height)
        let padded = NSImage(size: size, flipped: false) { @Sendable _ in
            image.draw(in: NSRect(origin: .zero, size: image.size))
            return true
        }
        padded.isTemplate = image.isTemplate
        return padded
    }
}
