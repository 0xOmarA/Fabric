package import AppKit
package import FabricComponents

/// The checkbox and radio choices exposed by the Preferences wrappers.
nonisolated package enum PrefsChoiceKind: Sendable, Hashable {
    /// A checkbox.
    case checkbox
    /// A radio.
    case radio

    /// The equivalent measured variant in the component target.
    var variant: ChoiceMarkVariant {
        switch self {
        case .checkbox: .preferences(.checkbox)
        case .radio: .preferences(.radio)
        }
    }
}

/// The shared choice control with Fabric's colour roles and window hit tracking.
package class FabricChoiceMark: ChoiceMarkView {
    /// The pointing hand where an enabled mark can be reached.
    package let pointerHand = PointerHand()
    /// Whether the mark takes the native web control's dark palette, as Slack's dialog radios do.
    private let webLook: Bool
    /// The colour roles' contrast the mark was last shown in.
    private var contrast = ContrastSetting.standard
    /// Whether the pointer is over the mark, which lightens a checked mark as the web control does.
    private var hovered = false {
        didSet {
            if hovered != oldValue, !isMixed {
                show(isOn: isChecked, label: accessibilityLabel() ?? "", contrast: contrast)
            }
        }
    }

    /// Builds a mark in the current appearance and hooks up Fabric's cursor tracking.
    package init(variant: ChoiceMarkVariant, isOn: Bool, label: String, webLook: Bool = false) {
        self.webLook = webLook
        super.init(variant: variant, isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: .standard, webLook: webLook))
        pointerHand.install(on: self)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The pointer came over the mark.
    override package func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hovered = isEnabled
    }

    /// The pointer left the mark.
    override package func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = false
    }

    /// A mark hosted in a Preferences row, or with `webLook` in a Slack dialog.
    package convenience init(kind: PrefsChoiceKind, isOn: Bool, label: String, webLook: Bool = false) {
        self.init(variant: kind.variant, isOn: isOn, label: label, webLook: webLook)
    }

    /// Choice marks are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Updates the shown value and the colour roles' contrast.
    package func show(isOn: Bool, label: String, contrast: ContrastSetting) {
        self.contrast = contrast
        show(isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: contrast, webLook: webLook, hovered: hovered))
    }

    /// Shows a value that is not known (`ChoiceMarkView.showMixed`) in the colour roles' contrast.
    package func showMixed(label: String, contrast: ContrastSetting) {
        self.contrast = contrast
        showMixed(label: label, palette: Self.palette(for: variant, contrast: contrast, webLook: webLook))
    }

    /// The same mark as a native button image, currently used by FormKit's radio.
    static func image(for variant: ChoiceMarkVariant, isOn: Bool, contrast: ContrastSetting) -> NSImage {
        image(for: variant, isOn: isOn, palette: palette(for: variant, contrast: contrast))
    }

    /// The measured role pairs of §3.13.2, and the web control's for Preferences and `webLook`, in the host's contrast.
    private static func palette(
        for variant: ChoiceMarkVariant, contrast: ContrastSetting, webLook: Bool = false, hovered: Bool = false
    ) -> ChoiceMarkPalette {
        let roles: (on: ColourRole, off: ColourRole, edge: ColourRole) =
            switch variant {
            case _ where webLook, .preferences: (hovered ? .checkboxCheckedHover : .checkboxChecked, .checkboxFill, .checkboxEdge)
            case .details: (.checkboxOn, .cardBackground, .metaText)
            case .setup: (.link, .cardBackground, .prefsChoiceEdge)
            }
        let ink: ColourRole = switch variant {
        case _ where webLook, .preferences: .checkboxMark
        case .setup: .onPrimary
        case .details: .prefsChoiceMark
        }
        return ChoiceMarkPalette(
            on: FabricColor.color(.fixed(roles.on), contrast: contrast),
            off: FabricColor.color(.fixed(roles.off), contrast: contrast),
            edge: FabricColor.color(.fixed(roles.edge), contrast: contrast),
            ink: FabricColor.color(.fixed(ink), contrast: contrast),
            pressedOverlay: { appearance in
                ContentButtonLook.fill(of: .outlined, in: .pressed, appearance: DesignAppearance(appearance, contrast: contrast))
            })
    }
}
