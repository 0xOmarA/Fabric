internal import SwiftUI

/// The report form (ES 1.8.1): an optional reason, an honest sentence about what a report does, and the result.
///
/// ```swift
/// ReportView(model: model) { dismiss() }
/// ```
struct ReportView: View {
    /// The model whose state is shown.
    let model: ReportModel
    /// Closes the sheet.
    let close: () -> Void
    /// The reason field.
    @State private var reason = ""

    /// One screen per state.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoomCopy.reportTitle)
                .font(.title2)
            switch model.state {
            case .editing(let problem, let failure):
                Text(RoomCopy.reportNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField(RoomCopy.reasonField, text: $reason, axis: .vertical)
                    .accessibilityLabel(RoomCopy.reasonField)
                    .lineLimit(3...6)
                if let problem {
                    NoticeRow(text: RoomCopy.problem(problem))
                }
                if let failure {
                    NoticeRow(text: RoomAdminCopy.failure(failure))
                }
                HStack {
                    TextButton(title: RoomCopy.cancel) { close() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    TextButton(title: RoomCopy.sendButton) { model.send(reason: reason) }
                        .keyboardShortcut(.defaultAction)
                }
            case .sending:
                BusyRow(text: RoomCopy.working, cancelLabel: RoomCopy.cancel) { model.reset() }
            case .sent:
                SuccessRow(text: RoomCopy.reported)
                HStack {
                    Spacer()
                    TextButton(title: RoomCopy.done) { close() }
                        .keyboardShortcut(.defaultAction)
                }
            case .timedOut:
                NoticeRow(text: RoomCopy.timedOut)
                HStack {
                    TextButton(title: RoomCopy.done) { close() }
                    Spacer()
                    TextButton(title: RoomCopy.tryAgain) { model.reset() }
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
