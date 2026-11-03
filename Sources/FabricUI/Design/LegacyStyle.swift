package import AppKit

/// The colours, fonts and symbols of the surfaces wave 14 has not redesigned yet, kept exactly as they were so lint L29
/// holds over the whole tree before those packages land (DESIGN.md 2.1, CR-W14-31 as revised by R3-1). Each entry names
/// the package whose redesign replaces it with a role of section 2, and goes with that redesign; nothing new may be
/// added here. W14.16 moved the system text colours the old token layer named here unchanged, when revision 3's roles
/// replaced that layer.
nonisolated package enum LegacyStyle {
    /// The system text and line colours of the surfaces not redrawn yet, exactly the AppKit colours they drew.
    package enum Ink: Sendable, CaseIterable {
        /// `labelColor` (W14.5's rows, W14.8's panels, W14.9's panes).
        case label
        /// `secondaryLabelColor`: status lines of the window, the inspector, the settings panes, the gallery, calls.
        case secondaryLabel
        /// `tertiaryLabelColor`: inline images not loaded yet (W14.5).
        case tertiaryLabel
        /// `separatorColor`: quote bars and rules in the timeline's text (W14.5).
        case separator
        /// `systemRed`: the timeline's failure marker (W14.5).
        case failure

        /// The AppKit colour.
        package var color: NSColor {
            switch self {
            case .label: SystemColour.label.color
            case .secondaryLabel: SystemColour.secondaryLabel.color
            case .tertiaryLabel: SystemColour.tertiaryLabel.color
            case .separator: SystemColour.separator.color
            case .failure: SystemColour.systemRed.color
            }
        }
    }

    /// The colour of `ink`, as the surface drew it before revision 3.
    package static func color(_ ink: Ink) -> NSColor {
        ink.color
    }

    /// The call window's name line (W14.12 redesigns the call window, [S25]).
    package static var callNameFont: NSFont {
        FabricFont.font(size: 20, weight: .semibold, design: .standard)
    }
    /// The call window's status line (W14.12).
    package static var callStatusFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }
    /// The call window's picture area behind the video (W14.12).
    package static var callPictureBackground: NSColor {
        SystemColour.black.color
    }

    /// A media gallery cell's name (W14.12 replaces the gallery with the Details tabs, CR-W14-10).
    package static var galleryItemNameFont: NSFont {
        FabricFont.font(size: 11, weight: .regular, design: .standard)
    }

    /// The health banner's symbol when it asks for attention (W14.13 replaces the banner with the health tiers).
    package static let healthAttentionSymbol = "exclamationmark.triangle.fill"
    /// The health banner's symbol while it waits (W14.13).
    package static let healthWaitingSymbol = "clock"
    /// The health banner's symbol colour when it asks for attention (W14.13).
    package static var healthAttentionColour: NSColor {
        SystemColour.systemOrange.color
    }

    /// A form notice's symbol (the forms packages W14.9 to W14.11 redesign the forms).
    package static let formNoticeSymbol = "exclamationmark.triangle"
    /// A form success line's symbol (W14.9 to W14.11).
    package static let formSuccessSymbol = "checkmark.circle"
    /// The security pane's verified line (W14.9).
    package static let securityVerifiedSymbol = "checkmark.shield"
    /// A joined room in the directory and space explorer (W14.10).
    package static let joinedSymbol = "checkmark"

    /// A composer pill's text (W14.7 redesigns the composer).
    package static var pillText: NSColor {
        SystemColour.controlAccent.color
    }
    /// A composer pill's capsule (W14.7).
    package static var pillFill: NSColor {
        SystemColour.controlAccent.color.withAlphaComponent(0.15)
    }
    /// Inline code and code blocks in the timeline's text (W14.5 redesigns the transcript with `codeBackground…`).
    package static var codeDecoration: NSColor {
        SystemColour.quaternaryLabel.color
    }
    /// The grey of a media box and a row avatar before their image arrives (W14.4 and W14.5 redesign rows and media).
    package static var placeholderFill: NSColor {
        SystemColour.quaternaryLabel.color
    }
    /// A focused timeline row's fill (W14.5 replaces it with the bubble's focus ring, C5).
    package static var focusedRowFill: NSColor {
        SystemColour.selectedContentBackground.color.withAlphaComponent(0.15)
    }
    /// The window's background and the hover bar's (W14.3 redesigns the window, W14.5 removes the hover bar).
    package static var windowBackground: NSColor {
        SystemColour.windowBackground.color
    }
    /// A pill's capsule in the timeline's text (W14.5 redesigns the transcript).
    package static var timelinePillFill: NSColor {
        SystemColour.controlAccent.color.withAlphaComponent(0.18)
    }
}
