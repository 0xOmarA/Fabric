internal import FabricPresentation
internal import SwiftUI

/// Carries out a banner's button: the app role opens the pane, asks for the permission or starts the sign-in
/// (ES 1.8.11, through PN's platform API for System Settings).
package protocol BannerActions {
    /// Carries out `button`.
    func perform(_ button: BannerButton)
}

/// The banner above the timeline: one line naming the cause and one button with the fix, or nothing when all is well.
///
/// ```swift
/// HealthBannerView(model: banners, actions: appActions)
/// ```
struct HealthBannerView: View {
    /// The model that chooses the banner.
    let model: HealthBannerModel
    /// Where the button leads.
    let actions: any BannerActions

    /// The banner, or nothing.
    var body: some View {
        if case .banner(let banner) = model.state {
            let content = BannerContent(banner)
            HStack(spacing: 12) {
                Image(systemName: content.severity == .attention ? LegacyStyle.healthAttentionSymbol : LegacyStyle.healthWaitingSymbol)
                    .foregroundStyle(Color(nsColor: content.severity == .attention ? LegacyStyle.healthAttentionColour : LegacyStyle.color(.secondaryLabel)))
                    .accessibilityHidden(true)
                Text(BannerCopy.text(of: banner))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let button = content.button {
                    Button {
                        actions.perform(button)
                    } label: {
                        Text(BannerCopy.label(of: button))
                    }
                }
            }
            .padding(10)
            .background(.quaternary)
            .accessibilityElement(children: .contain)
        }
    }
}

/// The progress line of a catch-up, shown in place of a banner (R2-PERFORMANCE-12): never a warning.
struct CatchUpLineView: View {
    /// The sentence, from `BannerCopy.catchUpLine`.
    let text: String

    /// The line.
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(.secondary)
        }
    }
}
