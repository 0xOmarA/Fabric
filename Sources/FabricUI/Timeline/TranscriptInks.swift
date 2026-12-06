internal import Foundation
internal import FabricPresentation
package import FabricTextLayout

/// The typography a message body uses wherever its row is drawn.
extension TimelineItem {
    /// The role shared by layout and drawing for a message or its outgoing echo.
    var transcriptBodyRole: TextRole {
        switch content {
        case .message(let item) where item.style == .notice: .messageNotice
        case .outgoing(let item) where item.style == .notice: .messageNotice
        case .message(let item) where item.style == .emote: .messageEmote
        case .outgoing(let item) where item.style == .emote: .messageEmote
        default: .messageBody
        }
    }
}

extension TextRole {
    /// The fixed palette role of a transcript body, resolved by the text view when it draws.
    nonisolated var transcriptBodyInk: ColourRole {
        if case .role(.fixed(let ink)) = colour { return ink }
        return .bodyText
    }
}

/// The transcript's link, mention and inline code inks from the colour roles.
extension TextInks {
    /// The inks of the colour roles in `appearance` (DESIGN.md 2.6.7, 2.6.9): a link's text in `link`, the blue of every
    /// other link in the app (Settings, sign-in), a pill's in `mentionOtherText`, code in `inlineCodeText`, and a code
    /// block's text in `codeText`.
    package static func roles(for appearance: Appearance) -> TextInks {
        let design: DesignAppearance =
            switch appearance {
            case .light: .light
            case .dark: .dark
            }
        return TextInks(
            link: ink(FabricColor.resolved(.link, in: design)),
            mention: ink(FabricColor.resolved(.mentionOtherText, in: design)),
            inlineCode: ink(FabricColor.resolved(.inlineCodeText, in: design)), codeBlock: ink(FabricColor.resolved(.codeText, in: design)))
    }

    /// `value` as an ink.
    private static func ink(_ value: SRGBValue) -> InkColour {
        InkColour(red: Double(value.red), green: Double(value.green), blue: Double(value.blue))
    }
}

/// The transcript's style sheet with the design roles' inks and inline code size.
extension StyleSheet {
    /// Lays out the body role at the transcript's size.
    func forBodyRole(_ role: TextRole) -> StyleSheet {
        guard role != .messageBody else { return self }
        let body = role.style
        let scale = CGFloat(textSize.points) / TextRole.messageBody.style.pointSize
        let height: Double? = if case .exact(let height) = body.lineHeight { Double(TextScaling.roundedToHalf(height * scale)) } else { nil }
        return withBody(BodyTypography(pointSize: Double(TextScaling.roundedToHalf(body.pointSize * scale)), lineHeight: height, italic: body.slant == .italic))
    }

    /// The transcript's sheet of `textSize` in `appearance`, using the inline code role at the same scale as the body.
    package static func transcript(textSize: TextSize, appearance: Appearance) -> StyleSheet {
        StyleSheet(
            textSize: textSize, appearance: appearance, inks: .roles(for: appearance),
            inlineCodePointSize: inlineCodePointSize(besideBody: textSize.points))
    }

    /// Inline code's size beside body text of `body` points: the inline code role at the body's scale, rounded to a half
    /// point as every transcript role is. The transcript and the message box both take it, so a chip has one size.
    package static func inlineCodePointSize(besideBody body: Double) -> Double {
        /// The body size as a multiple of the body role.
        let scale = CGFloat(body) / TextRole.messageBody.style.pointSize
        return Double(TextScaling.roundedToHalf(TextRole.inlineCode.style.pointSize * scale))
    }
}
