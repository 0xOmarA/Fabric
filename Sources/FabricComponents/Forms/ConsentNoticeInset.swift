package import SwiftUI

/// The short consent's warning holds a supplied mark and sentence inside its measured backing.
package struct ConsentNoticeInset<Mark: View, Sentence: View>: View {
    /// The backing colour resolved by the form.
    private let fill: Color
    /// The warning mark.
    private let mark: Mark
    /// The reason shown before confirmation.
    private let sentence: Sentence

    /// A warning with the application's chosen symbol and text.
    package init(fill: Color, @ViewBuilder mark: () -> Mark, @ViewBuilder sentence: () -> Sentence) {
        self.fill = fill
        self.mark = mark()
        self.sentence = sentence()
    }

    /// The C67 warning's 12 pt inset and 8 pt continuous corners.
    package var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            mark.accessibilityHidden(true)
            sentence.fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill))
        .accessibilityElement(children: .combine)
    }
}
