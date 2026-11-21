internal import AppKit
package import SwiftUI

/// The C69 field warning beneath a Settings field, with SwiftUI's native text baseline and reading order.
package struct InlineNoticeField<Sentence: View>: View {
    /// Settings fields place the warning sentence 6 pt after the triangle.
    private static var markGap: CGFloat { 6 }

    /// The caller's styled, wrapping sentence.
    private let sentence: Sentence
    /// The warning mark's current ink.
    private let tint: Color

    /// Creates a passive field notice. The field controls when it comes and goes.
    package init(tint: Color, @ViewBuilder sentence: () -> Sentence) {
        self.tint = tint
        self.sentence = sentence()
    }

    /// Puts the same warning mark on the first line of the Settings sentence.
    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.markGap) {
            Image(nsImage: RefusalTriangle.image()).renderingMode(.template).foregroundStyle(tint).accessibilityHidden(true)
            sentence
        }
    }
}
