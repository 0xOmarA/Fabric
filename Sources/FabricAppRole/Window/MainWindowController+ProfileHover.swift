internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

extension MainWindowController {
    /// Lets the hover card over a message's picture build its card in the window that shows the picture.
    static func installProfileHoverCard() {
        ProfileHoverCard.shared.reveal = { user, timeline, view in
            guard let controller = FormKit.window(of: view)?.windowController as? MainWindowController else { return }
            controller.revealProfileHoverCard(of: user, in: timeline, over: view)
        }
    }

    /// Builds the hover card of `user` over their picture `view` in `timeline` (Slack's member hover card), as the profile
    /// card reads them, and shows it if the pointer still rests there.
    func revealProfileHoverCard(of user: UserId, in timeline: TimelineKey, over view: NSView) {
        guard let session, session.surface.key == timeline.account else { return }
        let cards = ProfileHoverCard.shared
        let extras = askCardExtras(of: user, in: session, guest: session.capabilities.current.tokenAccess == .guest)
        session.ui.spawn { [weak self, weak session, weak view] _ in
            guard let session, let view else { return }
            let wanted: @MainActor () -> Bool = { [weak view] in view.map { cards.owner === $0 } ?? false }
            guard let read = await self?.readProfileCard(of: user, in: session, room: timeline.room, extras: extras, still: wanted), let self else {
                return
            }
            let card = ProfileCardController(content: read.content, hover: true) { [weak self, weak session] command in
                cards.close()
                guard let self, let session else { return }
                self.act(on: command, about: user, in: session, room: timeline.room)
            }
            var kept: PersonPicture?
            if let photo = read.photo {
                kept = self.showCardPhoto(photo, on: card, in: session)
                await self.waitForTheCardsPhoto(card)
            }
            guard wanted() else {
                kept?.cancel()
                return
            }
            cards.show(card, beside: view, keeping: kept)
        }
    }
}
