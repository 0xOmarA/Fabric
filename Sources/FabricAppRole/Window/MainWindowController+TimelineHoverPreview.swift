internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout
internal import FabricUI

extension MainWindowController {
    /// Routes transcript hover previews to the window and account that own the anchor.
    static func installTimelineHoverPreviews() {
        TimelineHoverPreview.shared.reveal = { request, view in
            guard let host = FormKit.window(of: view) else { return }
            let detached = host.contentViewController as? ActivityInboxController
            guard let controller = (host.windowController as? MainWindowController) ?? detached?.hoverWindow else { return }
            let activity = detached ?? controller.activityInbox.flatMap { view.isDescendant(of: $0.activityFeed) ? $0 : nil }
            let shown = activity?.previewSession ?? controller.session
            guard let session = shown, session.surface.key == request.timeline.account else { return }
            switch request.target {
            case .user(let user):
                controller.revealPersonPreview(of: user, request: request, over: view, in: session, activity: activity)
            case .room(let address, _):
                controller.revealRoomPreview(of: address, request: request, over: view, in: session, activity: activity)
            case .event, .roomNotification:
                break
            }
        }
    }

    private func revealPersonPreview(
        of user: UserId, request: TimelineHoverPreview.Request, over view: NSView, in session: AccountSession, activity: ActivityInboxController?
    ) {
        let previews = TimelineHoverPreview.shared
        let room = request.timeline.room
        let extras = askCardExtras(of: user, in: session, guest: session.capabilities.current.tokenAccess == .guest)
        session.ui.spawn { [weak self, weak session, weak view, weak activity] _ in
            guard let self, let session, let view else { return }
            let wanted: @MainActor () -> Bool = { [weak self, weak session, weak view, weak activity] in
                guard let view, let session else { return false }
                return (activity?.previewSession ?? self?.session) === session && previews.wants(request, over: view)
            }
            guard let read = await self.readProfileCard(of: user, in: session, room: room, extras: extras, still: wanted) else { return }
            let card = ProfileCardController(content: read.content, hover: true) { [weak self, weak session] command in
                previews.close()
                guard let self, let session, self.session === session else { return }
                self.act(on: command, about: user, in: session, room: room)
            }
            let picture = read.photo.flatMap { self.showCardPhoto($0, on: card, in: session) }
            guard wanted() else {
                picture?.cancel()
                return
            }
            previews.show(card, for: request, over: view, keeping: picture)
        }
    }

    private func revealRoomPreview(
        of address: FabricRichText.RoomOrAlias, request: TimelineHoverPreview.Request, over view: NSView, in session: AccountSession,
        activity: ActivityInboxController?
    ) {
        let previews = TimelineHoverPreview.shared
        let readers = session.surface.readers
        session.ui.spawn { [weak self, weak session, weak view, weak activity] _ in
            guard let self, let session, let view else { return }
            let details = try? await readers.read { snapshot throws(StoreFailure) -> (RoomSummaryRecord, Int)? in
                let room: RoomId
                switch address {
                case .id(let id): room = id
                case .alias(let alias):
                    let rooms = try KnownRoomAddresses.rooms(publishing: alias, in: snapshot)
                    guard rooms.count == 1, let id = rooms.first else { return nil }
                    room = id
                }
                guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else { return nil }
                return (summary, try ConversationMenuReads.joinedCount(of: room, in: snapshot))
            }.value
            guard (activity?.previewSession ?? self.session) === session, previews.wants(request, over: view) else { return }
            let locale = self.parts.locale
            let name = details.map { RoomListText.title(RoomTitle($0.0.displayName, locale: locale), locale: locale) } ?? address.rawValue
            let lastActivity = details.flatMap { details -> String? in
                let stamp = details.0.activity.timestamp
                guard stamp > 0 else { return nil }
                let date = Date(timeIntervalSince1970: Double(stamp) / 1_000)
                return L10n.roomHoverLastActivity(date: date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)))
            }
            let card = RoomHoverPreviewController(name: name, members: details?.1, lastActivity: lastActivity) { [weak self, weak session, weak activity] in
                previews.close()
                guard let self, let session, (activity?.previewSession ?? self.session) === session else { return }
                if let activity {
                    activity.openLink(request.target, request.timeline)
                } else {
                    self.pane.open(.mention(request.target), in: request.timeline)
                }
            }
            previews.show(card, for: request, over: view)
        }
    }
}
