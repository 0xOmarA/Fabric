package import SwiftUI

/// A form's file button: the chosen file's name in the caller's bordered style, never wider than the form.
package struct FormFileChoice<Style: ButtonStyle>: View {
    /// The chosen file's full name, absent before a choice.
    private let filename: String?
    /// The button's title before a choice.
    private let prompt: String
    /// The parent form's button style.
    private let style: Style
    /// Opens the caller's native file chooser.
    private let choose: () -> Void

    /// A button titled `filename`, or `prompt` before a choice, drawn in `style`, that runs `choose`.
    package init(filename: String?, prompt: String, style: Style, choose: @escaping () -> Void) {
        self.filename = filename
        self.prompt = prompt
        self.style = style
        self.choose = choose
    }

    /// Hugs a short name; a long one is cut in the middle so its beginning and extension stay visible, and the full name
    /// stays in the tooltip and for VoiceOver.
    package var body: some View {
        let title = filename ?? prompt
        Button(action: choose) {
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(style)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(title)
        .help(filename ?? "")
    }
}
