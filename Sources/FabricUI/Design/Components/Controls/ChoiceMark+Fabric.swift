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

    /// Builds a mark in the current appearance and hooks up Fabric's cursor tracking.
    package init(variant: ChoiceMarkVariant, isOn: Bool, label: String) {
        super.init(variant: variant, isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: .standard))
        pointerHand.install(on: self)
    }

    /// A mark hosted in a Preferences row.
    package convenience init(kind: PrefsChoiceKind, isOn: Bool, label: String) {
        self.init(variant: kind.variant, isOn: isOn, label: label)
    }

    /// Choice marks are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Updates the shown value and the colour roles' contrast.
    package func show(isOn: Bool, label: String, contrast: ContrastSetting) {
        show(isOn: isOn, label: label, palette: Self.palette(for: variant, contrast: contrast))
    }

    /// Shows a value that is not known (`ChoiceMarkView.showMixed`) in the colour roles' contrast.
    package func showMixed(label: String, contrast: ContrastSetting) {
        showMixed(label: label, palette: Self.palette(for: variant, contrast: contrast))
    }

    /// The same mark as a native button image, currently used by FormKit's radio.
    static func image(for variant: ChoiceMarkVariant, isOn: Bool, contrast: ContrastSetting) -> NSImage {
        image(for: variant, isOn: isOn, palette: palette(for: variant, contrast: contrast))
    }

    /// The measured role pairs of DESIGN C69 and §3.13.2, resolved in the host's contrast.
    private static func palette(for variant: ChoiceMarkVariant, contrast: ContrastSetting) -> ChoiceMarkPalette {
        let roles: (on: ColourRole, off: ColourRole, edge: ColourRole) =
            switch variant {
            case .preferences: (.prefsChoiceFill, .prefsChoiceWell, .prefsChoiceEdge)
            case .details: (.checkboxOn, .cardBackground, .metaText)
            case .setup: (.link, .cardBackground, .prefsChoiceEdge)
            }
        return ChoiceMarkPalette(
            on: FabricColor.color(.fixed(roles.on), contrast: contrast),
            off: FabricColor.color(.fixed(roles.off), contrast: contrast),
            edge: FabricColor.color(.fixed(roles.edge), contrast: contrast),
            ink: FabricColor.color(.fixed(variant == .setup ? .onPrimary : .prefsChoiceMark), contrast: contrast),
            pressedOverlay: { appearance in
                ContentButtonLook.fill(of: .outlined, in: .pressed, appearance: DesignAppearance(appearance, contrast: contrast))
            })
    }
}
