internal import FabricCore
internal import SwiftUI

/// The room directory (ES 1.8.1): search a server's public rooms, page through the results and join.
///
/// ```swift
/// DirectoryView(model: model)
/// ```
struct DirectoryView: View {
    /// The model whose state is shown.
    let model: DirectoryModel
    /// The search words.
    @State private var text = ""
    /// The server to search, blank for the user's own.
    @State private var server = ""

    /// The search fields, the results and the notice of the last action.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoomCopy.directoryTitle)
                .font(.title2)
            HStack {
                TextField(RoomCopy.searchField, text: $text)
                    .accessibilityLabel(RoomCopy.searchField)
                    .onSubmit { search() }
                TextField(RoomCopy.serverField, text: $server)
                    .accessibilityLabel(RoomCopy.serverField)
                    .frame(width: 160)
                TextButton(title: RoomCopy.searchButton) { search() }
            }
            switch model.state.activity {
            case .searching:
                BusyRow(text: RoomCopy.working, cancelLabel: nil) {}
            case .idle, .loadingMore, .joining:
                results
            }
            if let notice = model.state.notice {
                NoticeRow(text: RoomCopy.notice(notice))
            }
        }
        .padding(24)
        .frame(width: 560, height: 480)
    }

    /// The rooms found so far.
    @ViewBuilder private var results: some View {
        let state = model.state
        if state.query != nil && state.rooms.isEmpty && state.activity == .idle && state.notice == nil {
            Text(RoomCopy.nothingFound)
                .foregroundStyle(.secondary)
        }
        List {
            ForEach(state.rooms, id: \.id) { room in
                row(room, offer: model.offer(for: room), joining: state.activity == .joining(room.id))
            }
            if state.hasMore {
                TextButton(title: RoomCopy.moreButton) { model.loadMore() }
            }
        }
    }

    /// One room, with what its join rule offers (`DirectoryOffer`).
    private func row(_ room: PublicRoomSummary, offer: DirectoryOffer, joining: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(room.name?.revealForDisplay() ?? room.alias?.rawValue ?? room.id.rawValue)
                if let topic = room.topic {
                    Text(topic.revealForDisplay())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(RoomCopy.members(room.memberCount))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if joining {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(RoomCopy.working)
            } else {
                switch offer {
                case .joined:
                    Label(RoomCopy.joined, systemImage: LegacyStyle.joinedSymbol)
                case .requestSent:
                    Text(RoomCopy.requestSent)
                        .foregroundStyle(.secondary)
                case .join:
                    TextButton(title: RoomCopy.joinButton) { model.join(room) }
                case .askToJoin:
                    TextButton(title: RoomCopy.askToJoinButton) { model.knock(room, message: "") }
                case .needsInvitation:
                    Text(RoomCopy.needsInvitation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .needsFullAccount(let action):
                    Text(GuestCopy.needsFullAccount(action))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Starts a search; a server name that is not one is searched as the user's own.
    private func search() {
        model.search(text: text, server: try? ServerName(server.trimmingCharacters(in: .whitespaces)))
    }
}
