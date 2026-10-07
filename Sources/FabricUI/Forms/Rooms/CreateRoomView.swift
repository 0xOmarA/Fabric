internal import SwiftUI

/// The create-room form (ES 1.8.1): name, topic, who can join, address, encryption, invitations and the space
/// switch, with the problems of the last submission under the fields.
///
/// ```swift
/// CreateRoomView(model: model)
/// ```
struct CreateRoomView: View {
    /// The model whose state is shown.
    let model: CreateRoomModel
    /// The name field.
    @State private var name = ""
    /// The topic field.
    @State private var topic = ""
    /// Who can join.
    @State private var visibility = RoomVisibility.privateRoom
    /// Whether messages are encrypted.
    @State private var encrypted = true
    /// The address field.
    @State private var address = ""
    /// The invitation field.
    @State private var invitees = ""
    /// Whether the room is a space.
    @State private var isSpace = false

    /// One screen per state.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoomCopy.createTitle)
                .font(.title2)
            switch model.state {
            case .editing(let problems, let failure):
                fields(problems: problems, failure: failure)
            case .creating:
                BusyRow(text: RoomCopy.creating, cancelLabel: RoomCopy.cancel) { model.reset() }
            case .created:
                SuccessRow(text: RoomCopy.done)
            case .timedOut:
                NoticeRow(text: RoomCopy.timedOut)
                TextButton(title: RoomCopy.tryAgain) { model.reset() }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    /// The fields with the problems under them.
    private func fields(problems: [CreateRoomProblem], failure: RoomAdminFailure?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(RoomCopy.nameField, text: $name)
                .accessibilityLabel(RoomCopy.nameField)
            TextField(RoomCopy.topicField, text: $topic)
                .accessibilityLabel(RoomCopy.topicField)
            Picker(selection: $visibility) {
                Text(RoomCopy.privateRoom).tag(RoomVisibility.privateRoom)
                Text(RoomCopy.publicRoom).tag(RoomVisibility.publicRoom)
            } label: {
                Text(RoomCopy.visibilityField)
            }
            if visibility == .publicRoom {
                TextField(RoomCopy.addressField, text: $address)
                    .accessibilityLabel(RoomCopy.addressField)
            }
            Toggle(isOn: $encrypted) {
                Text(RoomCopy.encryptionField)
            }
            Text(RoomCopy.encryptionNote)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(RoomCopy.inviteesField, text: $invitees)
                .accessibilityLabel(RoomCopy.inviteesField)
            Toggle(isOn: $isSpace) {
                Text(RoomCopy.spaceField)
            }
            ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                NoticeRow(text: RoomCopy.problem(problem))
            }
            if let failure {
                NoticeRow(text: RoomAdminCopy.failure(failure))
            }
            HStack {
                Spacer()
                TextButton(title: RoomCopy.createButton) {
                    model.create(
                        name: name, topic: topic, visibility: visibility, encrypted: encrypted, address: address, invitees: invitees,
                        isSpace: isSpace)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}
