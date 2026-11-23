package import SwiftUI

/// The measured placements of a progress list row.
nonisolated package enum ProgressListRowMetrics {
    /// The least height of a row's first line, the Settings lists' 32 pt pitch less the gap under it.
    package static let lineHeight: CGFloat = 28
    /// The space between the title and the trailing status.
    package static let statusGap: CGFloat = 12
    /// The space from the first line to the meter or the detail under it.
    package static let underGap: CGFloat = 2
    /// The space under the row's last part.
    package static let bottomInset: CGFloat = 4
}

/// One item of a list whose items each make progress: its title at the leading edge, its status at the trailing edge
/// on the same line, then, when it has them, a meter and a detail line with its remedy under the title. Absent slots
/// take no space, so a row that is done is one line.
///
/// ```swift
/// ProgressListRow(title: { Text("Design reviews") }, status: { Text("43%") }, meter: { ProgressMeter(...) },
///                 detail: { EmptyView() }, action: { EmptyView() })
/// ```
package struct ProgressListRow<Title: View, Status: View, Meter: View, Detail: View, Action: View>: View {
    /// The item's name; the caller makes it one line that truncates.
    private let title: Title
    /// The status at the trailing edge ("Done", "43%").
    private let status: Status
    /// The meter under the title, or nothing.
    private let meter: Meter?
    /// The detail under the title, such as why it failed, or nothing.
    private let detail: Detail?
    /// The remedy after the detail, such as Retry, or nothing.
    private let action: Action?

    /// A row with the supplied slots; nil slots take no space.
    package init(
        title: () -> Title, status: () -> Status, meter: (() -> Meter)?, detail: (() -> Detail)?, action: (() -> Action)?
    ) {
        self.title = title()
        self.status = status()
        self.meter = meter?()
        self.detail = detail?()
        self.action = action?()
    }

    /// The first line, then the meter, then the detail with its remedy after it, or under it when the line is too narrow.
    package var body: some View {
        VStack(alignment: .leading, spacing: ProgressListRowMetrics.underGap) {
            HStack(alignment: .center, spacing: ProgressListRowMetrics.statusGap) {
                title.frame(maxWidth: .infinity, alignment: .leading)
                status.fixedSize()
            }
            .frame(minHeight: ProgressListRowMetrics.lineHeight)
            if let meter {
                meter
            }
            if detail != nil || action != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: FormFeedbackStyle.remedyGap) {
                        detail
                        action
                    }
                    VStack(alignment: .leading, spacing: FormFeedbackStyle.remedyGap) {
                        detail
                        action
                    }
                }
            }
        }
        .padding(.bottom, ProgressListRowMetrics.bottomInset)
        .accessibilityElement(children: .contain)
    }
}
