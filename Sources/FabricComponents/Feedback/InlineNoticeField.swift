package import AppKit
package import SwiftUI

/// A SwiftUI C69 line beneath the field or Settings row it describes.
package struct InlineNoticeField<Sentence: View, Action: View>: View {
    /// A field and a Settings read failure put 6 pt between the mark and the sentence.
    private static var markGap: CGFloat { 6 }
    /// A Settings retry moves down by the same gap it sets beside the sentence.
    private static var actionGap: CGFloat { 8 }

    /// The caller's styled, wrapping sentence.
    private let sentence: Sentence
    /// The current warning ink.
    private let tint: Color
    /// The notice's measured mark. Settings read failures retain their original symbol.
    private let symbol: NSImage?
    /// The retry offered for this failure, or nil when retry cannot help.
    private let retry: Action?
    /// Settings read failures group the line and its retry for VoiceOver.
    private let groupsContents: Bool

    /// A Settings read or write failure, using the original field symbol and the caller's native retry.
    package init(tint: Color, symbol: NSImage, retry: Action?, @ViewBuilder sentence: () -> Sentence) {
        self.init(tint: tint, symbol: symbol, retry: retry, groupsContents: true, sentence: sentence())
    }

    /// Supplies the display parts for either Settings placement.
    fileprivate init(tint: Color, symbol: NSImage?, retry: Action?, groupsContents: Bool, sentence: Sentence) {
        self.tint = tint
        self.symbol = symbol
        self.retry = retry
        self.groupsContents = groupsContents
        self.sentence = sentence
    }

    /// A field warning is passive. A retryable read or write failure places its recoverable action beside or beneath it.
    @ViewBuilder package var body: some View {
        if groupsContents {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Self.actionGap) {
                    label
                    retry
                }
                VStack(alignment: .leading, spacing: Self.actionGap) {
                    label
                    retry
                }
            }
            .accessibilityElement(children: .contain)
        } else {
            label
        }
    }

    /// Aligns the decorative mark to the first native text baseline.
    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.markGap) {
            Image(nsImage: symbol ?? RefusalTriangle.image()).renderingMode(.template).foregroundStyle(tint).accessibilityHidden(true)
            sentence
        }
    }
}

/// The passive field placement has no action view.
extension InlineNoticeField where Action == EmptyView {
    /// A passive field warning. The field controls when it comes and goes.
    package init(tint: Color, @ViewBuilder sentence: () -> Sentence) {
        self.init(tint: tint, symbol: nil, retry: nil, groupsContents: false, sentence: sentence())
    }
}
