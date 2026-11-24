package import SwiftUI

/// A one-time code and its existing Copy action; the caller owns the secret and its lifetime.
package struct SecretCodeCard<Action: View>: View {
    /// The text that is cleared by the owner on expiry or dismissal.
    private let code: String
    /// The card's appearance roles.
    private let fill: Color
    /// The code's appearance role.
    private let ink: Color
    /// The provided Copy action.
    private let action: Action

    /// Draws an ephemeral code with its copy control in the same card.
    package init(code: String, fill: Color, ink: Color, @ViewBuilder action: () -> Action) {
        self.code = code
        self.fill = fill
        self.ink = ink
        self.action = action()
    }

    /// Plain monospace text, spoken one character at a time, with the copy control beneath it.
    package var body: some View {
        VStack(spacing: 12) {
            Text(code)
                .font(.system(size: 20, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink)
                .multilineTextAlignment(.center)
                .accessibilityLabel(code.map(String.init).joined(separator: " "))
            action
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(fill, in: RoundedRectangle(cornerRadius: 8))
    }
}
