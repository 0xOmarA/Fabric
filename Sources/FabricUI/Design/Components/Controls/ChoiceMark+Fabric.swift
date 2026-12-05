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

    /// Builds a mark in the current appearance and hooks up Fabric's cursor tracking.
    package init(variant: ChoiceMarkVariant, isOn: Bool, label: String, webLook: Bool = false) {
        self.webLook = webLook
        super.init(variant: variant, isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: .standard, webLook: webLook))
        pointerHand.install(on: self)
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
        show(isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: contrast, webLook: webLook))
    }

    /// Shows a value that is not known (`ChoiceMarkView.showMixed`) in the colour roles' contrast.
    package func showMixed(label: String, contrast: ContrastSetting) {
        showMixed(label: label, palette: Self.palette(for: variant, contrast: contrast, webLook: webLook))
    }

    /// The same mark as a native button image, currently used by FormKit's radio.
    static func image(for variant: ChoiceMarkVariant, isOn: Bool, contrast: ContrastSetting) -> NSImage {
        image(for: variant, isOn: isOn, palette: palette(for: variant, contrast: contrast))
    }

    /// The measured role pairs of DESIGN C69 and §3.13.2 (the web control's with `webLook`), in the host's contrast.
    private static func palette(for variant: ChoiceMarkVariant, contrast: ContrastSetting, webLook: Bool = false) -> ChoiceMarkPalette {
        let roles: (on: ColourRole, off: ColourRole, edge: ColourRole) =
            switch variant {
            case _ where webLook: (.checkboxChecked, .checkboxFill, .checkboxEdge)
            case .preferences: (.prefsChoiceFill, .prefsChoiceWell, .prefsChoiceEdge)
            case .details: (.checkboxOn, .cardBackground, .metaText)
            case .setup: (.link, .cardBackground, .prefsChoiceEdge)
            }
        let ink: ColourRole = webLook ? .checkboxMark : variant == .setup ? .onPrimary : .prefsChoiceMark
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
