package import SwiftUI

/// The row spacing of a Settings review sheet.
nonisolated package enum SheetReviewRowStyle: Equatable, Sendable {
    /// Import diagnostics and contrast pairs.
    case diagnostics
    /// Access details, account checkboxes and permission choices.
    case approval

    /// The default icon uses the same 48 pt slot at either approval scope.
    package static let approvalIconSide: CGFloat = 48

    /// The existing gap between each role's rows.
    fileprivate var spacing: CGFloat { self == .approval ? 6 : 8 }
}

/// The measured rows that occupy the review's shared viewport.
package struct SheetReviewRows<Content: View>: View {
    /// The spacing for this review.
    private let style: SheetReviewRowStyle
    /// The rows and explanations.
    private let content: Content

    /// A review comprised of the supplied content.
    package init(_ style: SheetReviewRowStyle, @ViewBuilder content: () -> Content) {
        self.style = style
        self.content = content()
    }

    /// The rows share a leading alignment.
    package var body: some View {
        VStack(alignment: .leading, spacing: style.spacing) {
            content
        }
    }
}
