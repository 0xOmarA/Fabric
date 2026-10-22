internal import FabricPresentation
internal import FabricSearch
internal import SwiftUI

/// The invite form (ES 1.8.1): the people to invite, with people suggested for the entry being typed (DC 14.6), then
/// one line per person with how their invitation ended.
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
                    .onChange(of: people) { _, typed in model.suggestions.search(InviteModel.lastEntry(in: typed)) }
                suggestions(model.suggestions.state)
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

    /// The people suggested for the entry being typed; choosing one puts their Matrix ID in its place.
    @ViewBuilder
    private func suggestions(_ state: PeopleSuggestions) -> some View {
        switch state {
        case .none:
            EmptyView()
        case .searching:
            BusyRow(text: RoomCopy.peopleSearching, cancelLabel: nil) {}
        case .found(let found, let serverFailure):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(found, id: \.user) { person in
                    TextButton(title: RoomCopy.suggestion(person)) {
                        people = InviteModel.completing(people, with: person.user)
                    }
                    if case .mayNotReach = model.hints.hint(for: person.user) {
                        Text(GuestCopy.inviteAcrossServersHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let notice = RoomCopy.peopleServerFailure(serverFailure) {
                    NoticeRow(text: notice)
                }
            }
        case .unavailable:
            NoticeRow(text: RoomCopy.peopleUnavailable)
        case .timedOut:
            NoticeRow(text: RoomCopy.timedOut)
        }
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
