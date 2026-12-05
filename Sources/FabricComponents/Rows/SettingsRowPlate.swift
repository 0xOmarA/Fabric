package import AppKit
package import SwiftUI

/// The measured selection and keyboard outline shared across Settings lists (DESIGN.md C69, 3.14.13, 3.24.3).
package enum SettingsRowPlate {
    /// The three shipped row shapes.
    nonisolated package enum Variant: Sendable, Equatable {
        /// Account, category and command navigation at the leading edge of Settings.
        case navigation
        /// The shared inset tint on a Sessions device or Agents application.
        case listCard
        /// The Security device list's rounded, full-width selection.
        case securityDevice

        /// The navigation row's pitch: Slack's tab, its line, padding and edge, then the gap to the next.
        package static let navigationHeight: CGFloat = 32.75
        /// Clearance enclosing the hairline under Add Account.
        package static let navigationDividerBand: CGFloat = 17
        /// The Security device row's 52 pt content pitch.
        package static let securityHeight: CGFloat = 52
        /// Space at the leading edge of the navigation plate.
        package static let navigationInset: CGFloat = 16
        /// The vertical gap around a plate.
        package static let verticalInset: CGFloat = 2
        /// The extension outside the Sessions card's text inset.
        package static let listCardOutset: CGFloat = 6
        /// The selection's horizontal clearance from the Security card's edge.
        package static let securityInset: CGFloat = 4
        /// The selected navigation row's keyboard outline.
        package static let selectedOutline: CGFloat = 2
        /// The Add Account command's outer focus wash.
        package static let commandHalo: CGFloat = 3
        /// The Add Account command's focus line.
        package static let commandLine: CGFloat = 1

        /// The corner radius appropriate to the role.
        package var radius: CGFloat {
            switch self {
            case .navigation: 4
            case .listCard: 6
            case .securityDevice: 8
            }
        }

        /// The shape uses the row's bounds. The SwiftUI host grants the Sessions plate its extra horizontal space.
        package func frame(in bounds: CGRect) -> CGRect {
            let gap = Self.verticalInset
            switch self {
            case .navigation:
                let inset = Self.navigationInset
                return CGRect(x: bounds.minX + inset, y: bounds.minY + gap, width: max(bounds.width - inset, 0),
                              height: max(min(bounds.height, Self.navigationHeight) - gap * 2, 0))
            case .listCard:
                return bounds.insetBy(dx: 0, dy: gap)
            case .securityDevice:
                return bounds.insetBy(dx: Self.securityInset, dy: gap)
            }
        }
    }

    /// The table or SwiftUI host supplies the current interaction state.
    nonisolated package enum State: Sendable, Equatable {
        /// The row fills nothing.
        case rest
        /// An available unselected row has a pointer over it.
        case hovered
        /// A native pointer press is held on an uncommitted navigation choice.
        case pressed
        /// The chosen row, including its inactive-window version.
        case selected(active: Bool, keyboard: Bool)
        /// A standalone command, focused without choosing it.
        case command(hovered: Bool)

        /// Selection displaces hover. A command has its own focus appearance and never looks chosen.
        package static func pick(
            chosen: Bool, active: Bool = true, hovered: Bool, pressed: Bool = false, focused: Bool = false, command: Bool = false
        ) -> State {
            if chosen {
                return .selected(active: active, keyboard: active && focused)
            }
            if command {
                return .command(hovered: hovered)
            }
            return pressed ? .pressed : (hovered ? .hovered : .rest)
        }
    }

    /// The role inks resolved by the AppKit or SwiftUI Settings host.
    package struct Palette {
        /// Pointer wash.
        let hover: NSColor
        /// A held navigation choice has its own fill before the new pane opens.
        let pressed: NSColor
        /// Active selection.
        let selected: NSColor
        /// Window inactive selection.
        let inactive: NSColor
        /// Stroke placed over the selected fill.
        let selectedFocus: NSColor
        /// The command halo.
        let commandHalo: NSColor
        /// The command focus line.
        let commandLine: NSColor

        /// Only the navigation row supplies its keyboard inks. Other rows leave them clear.
        package init(
            hover: NSColor, selected: NSColor, inactive: NSColor = .clear,
            selectedFocus: NSColor = .clear, commandHalo: NSColor = .clear, commandLine: NSColor = .clear, pressed: NSColor? = nil
        ) {
            self.hover = hover
            self.pressed = pressed ?? hover
            self.selected = selected
            self.inactive = inactive
            self.selectedFocus = selectedFocus
            self.commandHalo = commandHalo
            self.commandLine = commandLine
        }
    }

    /// Fills exactly one plate, with any keyboard outline inside the same bounds.
    package static func draw(in bounds: CGRect, variant: Variant, state: State, palette: Palette) {
        let rect = variant.frame(in: bounds)
        guard rect.width > 0, rect.height > 0 else { return }
        let radius = variant.radius
        switch state {
        case .rest:
            break
        case .hovered:
            fill(rect, variant: variant, ink: palette.hover)
        case .pressed:
            fill(rect, variant: variant, ink: palette.pressed)
        case .selected(let active, let keyboard):
            fill(rect, variant: variant, ink: active ? palette.selected : palette.inactive)
            if keyboard {
                let width = Variant.selectedOutline
                let ringRadius = max(radius - width, 1)
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: width, dy: width), xRadius: ringRadius, yRadius: ringRadius)
                ring.lineWidth = width
                palette.selectedFocus.setStroke()
                ring.stroke()
            }
        case .command(let hovered):
            if hovered {
                fill(rect, variant: variant, ink: palette.hover)
            }
            let halo = Variant.commandHalo
            let width = Variant.commandLine
            let inner = rect.insetBy(dx: halo, dy: halo)
            let ring = NSBezierPath(roundedRect: rect, xRadius: radius + halo, yRadius: radius + halo)
            ring.append(NSBezierPath(roundedRect: inner, xRadius: radius, yRadius: radius))
            ring.windingRule = .evenOdd
            palette.commandHalo.setFill()
            ring.fill()
            let stroke = NSBezierPath(roundedRect: inner.insetBy(dx: width / 2, dy: width / 2),
                                      xRadius: radius - width / 2, yRadius: radius - width / 2)
            stroke.lineWidth = width
            palette.commandLine.setStroke()
            stroke.stroke()
        }
    }

    /// Divides the accounts and categories without inserting a focusable or selectable row.
    package static func drawNavigationDivider(in bounds: CGRect, flipped: Bool, ink: NSColor) {
        let band = Variant.navigationDividerBand
        let lineHeight: CGFloat = 1
        let centre = (band - lineHeight) / 2
        let y = bounds.minY + (flipped ? Variant.navigationHeight + centre : centre)
        let inset = Variant.navigationInset
        ink.setFill()
        CGRect(x: bounds.minX + inset, y: y, width: max(0, bounds.width - inset), height: lineHeight).fill()
    }

    /// The historical navigation uses circular corners. The content cards retain their continuous SwiftUI corners.
    private static func fill(_ rect: CGRect, variant: Variant, ink: NSColor) {
        let radius = variant.radius
        if variant == .navigation {
            ink.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        } else if let context = NSGraphicsContext.current?.cgContext {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
            context.setFillColor(ink.cgColor)
            context.addPath(shape.cgPath)
            context.fillPath()
        }
    }
}

/// The same Settings plate as a SwiftUI background. The row content and hit target remain the host's.
package struct SettingsRowPlateHost: View {
    /// The measured placement.
    private let variant: SettingsRowPlate.Variant
    /// The selection, hover and keyboard state.
    private let state: SettingsRowPlate.State
    /// The host's role colours.
    private let palette: SettingsRowPlate.Palette

    /// Installs a paint-only background behind an existing SwiftUI row.
    package init(variant: SettingsRowPlate.Variant, state: SettingsRowPlate.State, palette: SettingsRowPlate.Palette) {
        self.variant = variant
        self.state = state
        self.palette = palette
    }

    /// The native surface paints the same geometry as its AppKit sibling.
    package var body: some View {
        SettingsRowPlateBridge(variant: variant, state: state, palette: palette)
            .padding(.horizontal, variant == .listCard ? -SettingsRowPlate.Variant.listCardOutset : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Installs the AppKit painter behind a SwiftUI row.
private struct SettingsRowPlateBridge: NSViewRepresentable {
    /// The measured placement.
    let variant: SettingsRowPlate.Variant
    /// The selection, hover and keyboard state.
    let state: SettingsRowPlate.State
    /// The host's role colours.
    let palette: SettingsRowPlate.Palette

    /// Creates the decoration for the row.
    func makeNSView(context: Context) -> SettingsRowPlateView {
        SettingsRowPlateView(variant: variant, state: state, palette: palette)
    }

    /// SwiftUI can reuse the background when a row's choice or appearance changes.
    func updateNSView(_ view: SettingsRowPlateView, context: Context) {
        view.show(variant: variant, state: state, palette: palette)
    }
}

/// The Settings plate as an offscreen or SwiftUI native surface.
package final class SettingsRowPlateView: NSView {
    /// The measured placement.
    private var variant: SettingsRowPlate.Variant
    /// The selection, hover and keyboard state.
    private var state: SettingsRowPlate.State
    /// The role colours.
    private var palette: SettingsRowPlate.Palette

    /// A decoration ready to be installed behind its row.
    package init(variant: SettingsRowPlate.Variant, state: SettingsRowPlate.State, palette: SettingsRowPlate.Palette) {
        self.variant = variant
        self.state = state
        self.palette = palette
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// The host creates this decoration with its initial state.
    package required init?(coder: NSCoder) { nil }

    /// Changes appearance or state without replacing the row.
    package func show(variant: SettingsRowPlate.Variant, state: SettingsRowPlate.State, palette: SettingsRowPlate.Palette) {
        self.variant = variant
        self.state = state
        self.palette = palette
        needsDisplay = true
    }

    /// Decorative only. The row itself receives pointer input.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Delegates to the same painter as the AppKit navigation row.
    package override func draw(_ dirtyRect: NSRect) {
        SettingsRowPlate.draw(in: bounds, variant: variant, state: state, palette: palette)
    }
}
