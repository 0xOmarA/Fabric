package import FabricTextLayout

/// The transcript's link and mention inks from the colour roles.
extension TextInks {
    /// The inks of the colour roles in `appearance` (DESIGN.md 2.6.7, 2.6.9): a link's text in `link`, the blue of every
    /// other link in the app (Settings, sign-in), and a pill's in `mentionOtherText`. The text layout bakes them into the
    /// lines, so the transcript never keeps a blue of its own.
    package static func roles(for appearance: Appearance) -> TextInks {
        let design: DesignAppearance =
            switch appearance {
            case .light: .light
            case .dark: .dark
            }
        return TextInks(link: ink(FabricColor.resolved(.link, in: design)), mention: ink(FabricColor.resolved(.mentionOtherText, in: design)))
    }

    /// `value` as an ink.
    private static func ink(_ value: SRGBValue) -> InkColour {
        InkColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue))
    }
}

/// The transcript's style sheet with the colour roles' inks.
extension StyleSheet {
    /// The transcript's sheet of `textSize` in `appearance`, its link and mention inks the colour roles' (`TextInks.roles`).
    package static func transcript(textSize: TextSize, appearance: Appearance) -> StyleSheet {
        StyleSheet(textSize: textSize, appearance: appearance, inks: .roles(for: appearance))
    }
}
