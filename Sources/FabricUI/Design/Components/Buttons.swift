package import AppKit
package import FabricComponents

/// The buttons Fabric draws in sheets, cards and other content (DESIGN.md C67), on borderless `NSButton`s with the
/// system font. Glass buttons are only where 2.9.2 puts glass; these are content and never glass.
nonisolated package enum ContentButtonStyle: Sendable, Hashable, CaseIterable {
    /// Outlined (secondary): 28 pt, radius 6, 1 pt `controlEdge` on `cardBackground`, 13 pt Semibold, 12 pt padding.
    case outlined
    /// Small outlined: 22 pt, radius 5, 12 pt Semibold, 8 pt padding, for inline actions (Try Again, local notices).
    case smallOutlined
    /// Green (primary): the outlined shape filled `primaryGreen`, the title in `onPrimary`; the default button.
    case green
    /// Destructive: the shape filled `destructiveFill`, the title in `onPrimary`; never the default where the action
    /// cannot be undone.
    case destructive
    /// Plain: a symbol with no bezel, a `rowHover` fill while hovered, radius 6.
    case plain
    /// A modal's close: a bare glyph in a 36 pt square, Slack's grey plate and a brighter glyph while hovered, radius 8.
    case modalClose

    /// The button's height.
    package var height: CGFloat {
        switch self {
        case .outlined, .green, .destructive: 28
        case .smallOutlined: 22
        case .plain: 20
        case .modalClose: 36
        }
    }

    /// The corner radius.
    package var radius: CGFloat {
        switch self {
        case .smallOutlined: 5
        case .outlined, .green, .destructive, .plain: 6
        case .modalClose: 8
        }
    }

    /// The horizontal padding.
    package var padding: CGFloat {
        switch self {
        case .outlined, .green, .destructive: 12
        case .smallOutlined: 8
        case .plain, .modalClose: 0
        }
    }

    /// The title's size and weight.
    package var font: NSFont {
        switch self {
        case .smallOutlined: FabricFont.font(size: 12, weight: .semibold, design: .standard)
        case .outlined, .green, .destructive, .plain, .modalClose: FabricFont.font(size: 13, weight: .semibold, design: .standard)
        }
    }

    /// The fill role, nil where the button has none at rest.
    package var fill: ColourRole? {
        switch self {
        case .outlined, .smallOutlined: .cardBackground
        case .green: .primaryButton
        case .destructive: .destructiveFill
        case .plain, .modalClose: nil
        }
    }

    /// The title's role.
    package var ink: ColourRole {
        switch self {
        case .outlined, .smallOutlined, .plain: .bodyText
        case .modalClose: .iconButtonGlyph
        case .green, .destructive: .onPrimary
        }
    }

    /// Whether the button draws the 1 pt `controlEdge`.
    package var hasEdge: Bool {
        self == .outlined || self == .smallOutlined
    }

    /// The measured width of the C67 outline.
    package var edgeWidth: CGFloat {
        hasEdge ? 1 : 0
    }

    /// The title's Return policy follows the kind of action.
    var purpose: ContentButtonPurpose {
        switch self {
        case .green: .defaultAction
        case .destructive: .destructive
        case .outlined, .smallOutlined, .plain, .modalClose: .ordinary
        }
    }
}

/// Connects the C67 button to Fabric's pointer routing and appearance roles.
package final class ContentButton: ContentButtonView, PointerHoverable {
    /// The hover route follows the button's actual hit area.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where the button acts.
    package let pointerHand = PointerHand()
    /// The button's measured style.
    package let style: ContentButtonStyle
    /// The title or symbol's role.
    package let ink: ColourRole
    /// The font of a text button.
    package let titleFont: NSFont
    /// The contrast used for Fabric's palette roles.
    package var contrast: ContrastSetting = .standard {
        didSet { setColours(Self.palette(style: style, ink: ink, contrast: contrast)) }
    }

    /// A C67 text action. A green action takes Return and an irreversible action does not.
    package convenience init(title: String, style: ContentButtonStyle, font: NSFont? = nil, reach: ActionButtonReach = .native) {
        let titleFont = font ?? style.font
        self.init(.title(title, titleFont), style: style, ink: style.ink, font: titleFont, reach: reach)
    }

    /// A C67 icon action whose label names both its button and its tooltip.
    package convenience init(symbol: SymbolUse, label: String, ink: ColourRole = ContentButtonStyle.plain.ink, reach: ActionButtonReach = .native) {
        self.init(.icon(FabricSymbol.image(symbol), label), style: .plain, ink: ink, font: ContentButtonStyle.plain.font, reach: reach)
    }

    /// A C67 icon action drawing a supplied template glyph, as Slack's own paths.
    package convenience init(glyph: NSImage, label: String, ink: ColourRole = ContentButtonStyle.plain.ink, reach: ActionButtonReach = .native) {
        self.init(.icon(glyph, label), style: .plain, ink: ink, font: ContentButtonStyle.plain.font, reach: reach)
    }

    /// A modal's close drawing `glyph`, Slack's modal close.
    package convenience init(modalClose glyph: NSImage, label: String, reach: ActionButtonReach = .native) {
        let style = ContentButtonStyle.modalClose
        self.init(.icon(glyph, label), style: style, ink: style.ink, font: style.font, reach: reach)
    }

    /// A button with a measured face, explicit first-click reach and the common inside edge.
    private init(_ content: ContentButtonLabel, style: ContentButtonStyle, ink: ColourRole, font: NSFont, reach: ActionButtonReach) {
        self.style = style
        self.ink = ink
        titleFont = font
        let edge = InsideEdgeLayer()
        let metrics = ContentButtonMetrics(
            height: style.height, radius: style.radius, padding: style.padding, outlineWidth: style.edgeWidth,
            fixedWidth: style == .plain || style == .modalClose ? style.height : nil)
        super.init(
            content, metrics: metrics, purpose: style.purpose, reach: reach, edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(Self.palette(style: style, ink: ink, contrast: .standard)))
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The appearance recorded by the existing button sidecar and caller tests.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// The current face in the existing caller-facing state vocabulary.
    package var lookState: ContentButtonState {
        ContentButtonState(faceState)
    }

    /// Whether pointer tracking puts the button in its hovered face.
    package var isHovered: Bool { isHovering }

    /// Whether AppKit is tracking a press inside the button.
    package var isPressed: Bool { isTrackingPress }

    /// Feeds actual hit reach into the same state as AppKit's pressed appearance.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// Resolves C67's role colours at the component's current state.
    private static func palette(
        style: ContentButtonStyle, ink: ColourRole, contrast: ContrastSetting
    ) -> @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours {
        { native, state, _ in
            let appearance = DesignAppearance(native, contrast: contrast)
            let lit = style == .modalClose && state != .rest
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: style, in: ContentButtonState(state), appearance: appearance),
                ink: FabricColor.resolved(lit ? .iconButtonGlyphHover : ink, in: appearance).color,
                edge: FabricColor.resolved(.controlEdge, in: appearance).color)
        }
    }
}

/// What a content button draws in each state (DESIGN C67): outlined and plain buttons fill `rowHover` while hovered and
/// that fill once more while pressed; filled buttons (green, destructive) darken their fill a step on hover and two while
/// pressed, as the lead's decision for Slack's primary buttons asks (2026-11-13).
nonisolated package enum ContentButtonLook {
    /// How much darker a filled button gets per step.
    package static let filledStep: CGFloat = 0.1

    /// The fill of `style` in `state`, in `appearance`; nil where the button has none.
    package static func fill(of style: ContentButtonStyle, in state: ContentButtonState, appearance: DesignAppearance) -> NSColor? {
        switch (style, state) {
        case (_, .rest):
            return style.fill.map { FabricColor.resolved($0, in: appearance).color }
        case (.outlined, .hovered), (.smallOutlined, .hovered), (.plain, .hovered):
            return FabricColor.resolved(.rowHover, in: appearance).color
        case (.modalClose, .hovered):
            return FabricColor.resolved(.modalCloseHover, in: appearance).color
        case (.modalClose, .pressed):
            return FabricColor.resolved(.headerButtonPressed, in: appearance).color
        case (.outlined, .pressed), (.smallOutlined, .pressed), (.plain, .pressed):
            let hover = FabricColor.resolved(.rowHover, in: appearance).color
            return hover.withAlphaComponent(min(1, hover.alphaComponent * 2))
        case (.green, _), (.destructive, _):
            let base = style.fill.map { FabricColor.resolved($0, in: appearance).color } ?? .clear
            let steps: CGFloat = state == .pressed ? 2 : 1
            return base.blended(withFraction: filledStep * steps, of: .black) ?? base
        }
    }
}

/// The existing AppKit and SwiftUI callers' button state.
nonisolated package enum ContentButtonState: CaseIterable, Hashable, Sendable {
    /// At rest.
    case rest
    /// The pointer can reach the action.
    case hovered
    /// The button is tracking a press.
    case pressed

    /// Adapts a native kit button's state to the existing caller-facing type.
    package init(_ state: ButtonFaceState) {
        switch state {
        case .rest: self = .rest
        case .hovered: self = .hovered
        case .pressed: self = .pressed
        }
    }
}

/// A system push button tinted through `bezelColor` with a colour role (C38's full page: the one `primaryGreen` push
/// button [D44]). The role is kept, so the bezel re-resolves when the appearance changes and the render sidecar can
/// record which role tints it: offscreen the system does not draw the tint (2.9.11), so the sidecar is where it shows.
package final class TintedPushButton: TintedPushButtonView {
    /// The role the bezel takes.
    package let bezelRole: ColourRole
    /// The display options' contrast: the bezel takes the role's increased-contrast value under Increase Contrast
    /// (`primaryGreen` #006249, 2.6.12, 2.9.9). A change re-resolves the bezel, as an appearance change does.
    package var contrast: ContrastSetting {
        didSet {
            if contrast != oldValue {
                refreshTint(Self.palette(bezelRole, contrast: contrast))
            }
        }
    }

    /// A push button titled `title` at `size`, its bezel in `bezelRole`.
    package init(title: String, size: NSControl.ControlSize, bezelRole: ColourRole, contrast: ContrastSetting = .standard) {
        self.bezelRole = bezelRole
        self.contrast = contrast
        super.init(title: title, size: size, tint: Self.palette(bezelRole, contrast: contrast))
        pointerHand.install(on: self)
    }

    /// The pointing hand where a click on the button acts; the system draws its hover and pressed bezel.
    package let pointerHand = PointerHand()

    /// Buttons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The appearance the bezel's colour resolves in.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// Resolves a bezel role and contrast for the native button.
    private static func palette(_ role: ColourRole, contrast: ContrastSetting) -> (NSAppearance) -> NSColor {
        { appearance in FabricColor.resolved(role, in: DesignAppearance(appearance, contrast: contrast)).color }
    }
}
