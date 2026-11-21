package import AppKit
package import SwiftUI

/// The readable ID allocation within the Settings account header (DESIGN.md 3.24.2).
package struct SettingsAccountIdentifier {
    /// The complete ID VoiceOver reads.
    package let complete: String
    /// The text that fits the ID allocation, with the localpart abbreviated when necessary.
    package let displayed: String
    /// The width reserved for the ID before laying out the display name.
    package let width: CGFloat

    /// Measures a user ID or the guest label in the header's detail font.
    package init(_ text: String, server: String?, font: NSFont) {
        complete = text
        let limit = FormSectionMetrics.measure / 2
        let necessary = Self.width(of: text, font: font)
        if let server, necessary > limit {
            displayed = "@…:\(server)"
            width = min(Self.width(of: displayed, font: font), limit)
        } else {
            displayed = text
            width = min(necessary, limit)
        }
    }

    /// Rounds up the advance so a full-size fragment does not acquire a second ellipsis.
    private static func width(of text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// The one-line account name and distinguishing ID above the Settings tabs.
package struct SettingsAccountIdentity<Name: View, Detail: View>: View {
    /// The display name, which yields space when the identity needs it.
    private let name: Name
    /// The identity's one-line content.
    private let detail: Detail
    /// The measured and accessible ID allocation.
    private let identifier: SettingsAccountIdentifier

    /// Preserves the styled name and detail while giving the ID its own space.
    package init(
        identifier: SettingsAccountIdentifier, @ViewBuilder name: () -> Name, @ViewBuilder detail: (String) -> Detail
    ) {
        self.identifier = identifier
        self.name = name()
        self.detail = detail(identifier.displayed)
    }

    /// Keeps the name on its baseline and the server in the visible part of the detail.
    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            name.lineLimit(1).truncationMode(.tail).accessibilityAddTraits(.isHeader)
            detail.lineLimit(1).truncationMode(.head)
                .frame(width: identifier.width, alignment: .leading)
                .accessibilityLabel(identifier.complete)
            Spacer(minLength: 8)
        }
    }
}
