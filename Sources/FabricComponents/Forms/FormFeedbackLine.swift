package import AppKit
package import SwiftUI

/// The compact mark and text in a form's refusal or pending state.
nonisolated package enum FormFeedbackStyle: Equatable, Sendable {
    /// A 13 pt weather mark before the refusal.
    case refusal
    /// A compact shared progress sign beside the pending sentence.
    case progress
    /// An inset warning inside the confirmation body.
    case warningCard

    /// The warning glyph's size in a confirmation.
    package static let warningGlyph: CGFloat = 16
    /// The tint wraps the warning copy and glyph.
    fileprivate static let warningInset: CGFloat = 12
    /// The continuous corner of an inset warning.
    fileprivate static let warningRadius: CGFloat = 8

    /// The size of the progress sign used by a form's adjacent status copy.
    package static let progressSide: CGFloat = 14

    /// Distance between the explanatory copy and its mark.
    fileprivate var markGap: CGFloat { self == .refusal ? 6 : 8 }

    /// The weather symbol's measured size.
    package static let refusalMarkSide: CGFloat = 13
    /// The compact outlined remedy in an AppKit form.
    package static let remedyHeight: CGFloat = 24

    /// Moves a remedy below the explanation when the row wraps.
    package static let remedyGap: CGFloat = 8

    /// Places the notice and its available action in AppKit's native reading and key-view order.
    @MainActor package func install(in stack: NSStackView, mark: NSView, words: NSTextField, action: NSButton?) {
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = markGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(mark)
        stack.addArrangedSubview(words)
        if let action {
            stack.addArrangedSubview(action)
            stack.setCustomSpacing(Self.remedyGap, after: words)
            action.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
    }
}

/// A form's pending or refused line with the remedy kept after its explanatory words.
package struct FormFeedbackLine<Mark: View, Words: View, Action: View>: View {
    /// The line's measured placement.
    private let style: FormFeedbackStyle
    /// A decorative warning glyph or shared progress sign.
    private let mark: Mark
    /// The text that describes the state.
    private let words: Words
    /// The remedy, when available.
    private let action: Action
    /// An optional resolved tint for the warning card.
    private let fill: Color?

    /// Supplies a styled mark, explanation and the available action.
    package init(
        _ style: FormFeedbackStyle, fill: Color? = nil, @ViewBuilder mark: () -> Mark, @ViewBuilder words: () -> Words, @ViewBuilder action: () -> Action
    ) {
        self.style = style
        self.fill = fill
        self.mark = mark()
        self.words = words()
        self.action = action()
    }

    /// Shifts the remedy below the explanation only when the horizontal arrangement cannot fit.
    package var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: FormFeedbackStyle.remedyGap) {
                line
                action
            }
            VStack(alignment: .leading, spacing: FormFeedbackStyle.remedyGap) {
                line
                action
            }
        }
        .padding(style == .warningCard ? FormFeedbackStyle.warningInset : 0)
        .frame(maxWidth: style == .warningCard ? .infinity : nil, alignment: .leading)
        .background {
            if let fill {
                RoundedRectangle(cornerRadius: FormFeedbackStyle.warningRadius, style: .continuous).fill(fill)
            }
        }
        .accessibilityElement(children: style == .warningCard ? .combine : .contain)
    }

    /// Keeps the mark decorative and the text visible against the line's full width.
    private var line: some View {
        HStack(alignment: style == .progress ? .top : .firstTextBaseline, spacing: style.markGap) {
            mark.accessibilityHidden(true)
            words
        }
    }

    /// A decorative, tinted native glyph for an inset warning.
    @ViewBuilder package static func warningGlyph(_ image: NSImage?, tint: Color) -> some View {
        if let image {
            Image(nsImage: image).renderingMode(.template).foregroundStyle(tint)
        }
    }
}

/// A verification refusal with a decorative system symbol and a wrapping explanation.
package struct FormRefusalLine: View {
    /// The explanation shown to the person.
    private let text: String
    /// The system symbol named by the form.
    private let symbol: String

    /// Places the form's warning symbol beside its explanation.
    package init(_ text: String, symbol: String) {
        self.text = text
        self.symbol = symbol
    }

    /// Uses the same refusal measure as other forms.
    package var body: some View {
        FormFeedbackLine(.refusal) {
            Image(systemName: symbol)
        } words: {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } action: {
            EmptyView()
        }
        .foregroundStyle(.secondary)
    }
}

/// The native retry control shown beside a recoverable form error.
package struct FormFeedbackRetry: View {
    /// The space between the arrow and the title.
    private static let symbolGap: CGFloat = 4
    /// The translated action title.
    private let title: String
    /// The decorative retry arrow.
    private let symbol: NSImage
    /// Retries the form's read or update.
    private let retry: () -> Void
    /// The existing native control size for this placement.
    private let size: ControlSize

    /// Uses the caller's translated action and the form's symbol role.
    package init(_ title: String, symbol: NSImage, size: ControlSize = .regular, retry: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.size = size
        self.retry = retry
    }

    /// Keeps the original native prominence, size and accessible title.
    package var body: some View {
        Button(action: retry) {
            HStack(spacing: Self.symbolGap) {
                Image(nsImage: symbol).renderingMode(.template).accessibilityHidden(true)
                Text(title)
            }
        }
        .buttonStyle(.bordered).controlSize(size).fixedSize().accessibilityLabel(title)
    }
}
