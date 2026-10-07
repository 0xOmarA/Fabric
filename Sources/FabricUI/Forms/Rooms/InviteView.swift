internal import SwiftUI

/// The invite form (ES 1.8.1): the people to invite, then one line per person with how their invitation ended.
///
/// ```swift
/// InviteView(model: model) { dismiss() }
/// ```
struct InviteView: View {
    /// The model whose state is shown.
    let model: InviteModel
    /// Closes the sheet.
    let close: () -> Void
    /// The people field.
    @State private var people = ""

    /// One screen per state.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoomCopy.inviteTitle)
                .font(.title2)
            switch model.state {
            case .editing(let problems):
                TextField(RoomCopy.peopleField, text: $people)
                    .accessibilityLabel(RoomCopy.peopleField)
                    .onSubmit { model.invite(people) }
                ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                    NoticeRow(text: RoomCopy.problem(problem))
                }
                HStack {
                    TextButton(title: RoomCopy.cancel) { close() }
                    Spacer()
                    TextButton(title: RoomCopy.inviteButton) { model.invite(people) }
                        .keyboardShortcut(.defaultAction)
                }
            case .inviting(let done, let remaining):
                results(done)
                BusyRow(text: RoomCopy.inviting(remaining: remaining), cancelLabel: RoomCopy.cancel) { model.reset() }
            case .finished(let all):
                results(all)
                HStack {
                    Spacer()
                    TextButton(title: RoomCopy.done) { close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    /// One line per person invited so far.
    private func results(_ results: [InviteResult]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                if case .invited? = result.outcome {
                    SuccessRow(text: RoomCopy.result(result))
                } else {
                    NoticeRow(text: RoomCopy.result(result))
                }
            }
        }
    }
}
