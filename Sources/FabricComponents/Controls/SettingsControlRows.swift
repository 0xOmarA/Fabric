package import AppKit
package import SwiftUI

/// The C69 spacing between Settings controls and their labels and notes.
nonisolated package enum SettingsControlRowMetrics {
    /// The horizontal separation between Settings actions.
    package static let actionGap: CGFloat = 8
    /// The space between a title or question and its controls.
    package static let entryGap: CGFloat = 6
    /// The gap after an independent Settings control row.
    package static let rowGap: CGFloat = 10
    /// The gap after a section banner.
    package static let bannerGap: CGFloat = 12
}

/// A group of fitted Settings actions in reading order.
package struct SettingsActionGroup<Actions: View>: View {
    /// The kit's native styles and action labels supplied by the host.
    private let actions: Actions
    /// Whether this group is the row's only content.
    private let standalone: Bool

    /// Builds an inline or standalone group.
    package init(standalone: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.standalone = standalone
        self.actions = actions()
    }

    /// The buttons retain their natural widths.
    package var body: some View {
        HStack(spacing: SettingsControlRowMetrics.actionGap) { actions }
            .padding(.bottom, standalone ? SettingsControlRowMetrics.rowGap : 0)
    }
}

/// A question and its shared action group below an editor.
package struct SettingsConfirmationLine<Prompt: View, Actions: View>: View {
    /// The question supplied by the host.
    private let prompt: Prompt
    /// The shared group of native actions.
    private let actions: Actions

    /// Builds the confirmation out of the prompt and its actions.
    package init(@ViewBuilder prompt: () -> Prompt, @ViewBuilder actions: () -> Actions) {
        self.prompt = prompt()
        self.actions = actions()
    }

    /// Fits the actions below the question.
    package var body: some View {
        VStack(alignment: .leading, spacing: SettingsControlRowMetrics.entryGap) {
            prompt
            actions
        }
    }
}

/// An editor refusal note whose decorative glyph aligns on the first text baseline.
package struct SettingsFieldNote<Content: View>: View {
    /// The explanatory text.
    private let content: Content

    /// The decorative mark for an error or warning.
    private let glyph: NSImage
    /// The mark's role colour in this placement.
    private let ink: Color

    /// Keeps the supplied note label and its decorative glyph together.
    package init(glyph: NSImage, ink: Color, @ViewBuilder content: () -> Content) {
        self.glyph = glyph
        self.ink = ink
        self.content = content()
    }

    /// The form row places this note below its editor.
    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SettingsControlRowMetrics.entryGap) {
            Image(nsImage: glyph).renderingMode(.template).foregroundStyle(ink).accessibilityHidden(true)
            content
        }
    }
}

/// The measured space occupied by a Settings section's existing banner component.
package struct SettingsBannerPlacement<Banner: View>: View {
    /// The banner's fitted dimensions.
    private let size: CGSize
    /// The banner that owns its content and actions.
    private let banner: Banner

    /// Gives the banner its measured dimensions and row spacing.
    package init(size: CGSize, @ViewBuilder banner: () -> Banner) {
        self.size = size
        self.banner = banner()
    }

    /// Keeps the banner at the section measure, above the next row.
    package var body: some View {
        banner.frame(width: size.width, height: size.height).padding(.bottom, SettingsControlRowMetrics.bannerGap)
    }
}
