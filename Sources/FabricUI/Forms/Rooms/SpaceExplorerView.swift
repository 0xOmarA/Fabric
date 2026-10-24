internal import FabricCore
internal import SwiftUI

/// The space explorer (ES 1.8.1): the rooms of a space with a join button each and "Join All Rooms of This Space".
///
/// ```swift
/// SpaceExplorerView(model: model)
/// ```
struct SpaceExplorerView: View {
    /// The model whose state is shown.
    let model: SpaceExplorerModel

    /// The children and the notice of the last action.
    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(RoomCopy.spaceTitle)
                    .font(.title2)
                Spacer()
                TextButton(title: RoomCopy.joinAllButton) { model.joinAll() }
                    .disabled(state.activity != .idle || state.children.isEmpty)
            }
            switch state.activity {
            case .loading:
                BusyRow(text: RoomCopy.working, cancelLabel: nil) {}
            case .joiningAll(let remaining):
                BusyRow(text: RoomCopy.inviting(remaining: remaining), cancelLabel: nil) {}
                children(state)
            case .idle, .joining:
                children(state)
            }
            if let notice = state.notice {
                NoticeRow(text: RoomCopy.notice(notice))
            }
        }
        .padding(24)
        .frame(width: 560, height: 480)
    }

    /// The list of children.
    @ViewBuilder private func children(_ state: SpaceExplorerState) -> some View {
        if state.children.isEmpty && state.activity == .idle && state.notice == nil {
            Text(RoomCopy.spaceEmpty)
                .foregroundStyle(.secondary)
        }
        List {
            ForEach(state.children, id: \.id) { child in
                row(child, joined: child.joined || state.joined.contains(child.id), joining: state.activity == .joining(child.id))
            }
            if state.hasMore {
                TextButton(title: RoomCopy.moreButton) { model.loadMore() }
            }
        }
    }

    /// One child.
    private func row(_ child: SpaceChild, joined: Bool, joining: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(child.name?.revealForDisplay() ?? child.id.rawValue)
                Text(RoomCopy.members(child.memberCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if joined {
                Label(RoomCopy.joined, systemImage: LegacyStyle.joinedSymbol)
            } else if joining {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(RoomCopy.working)
            } else {
                TextButton(title: RoomCopy.joinButton) { model.join(child) }
            }
        }
    }
}
