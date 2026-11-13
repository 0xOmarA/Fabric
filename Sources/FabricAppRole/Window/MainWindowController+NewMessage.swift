internal import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
internal import FabricStore
package import FabricUI
internal import FabricWork

/// The New Message pane the window shows over its conversation card (DESIGN.md 3.17.1), with what it opened over.
@MainActor
package struct NewMessagePresence {
    /// The pane.
    package let pane: NewMessagePaneController
    /// Its suggestions' pictures.
    let photos: SuggestionPhotoSource
    /// The account it belongs to.
    let account: AccountKey
    /// The conversation shown when it opened.
    let over: RoomId?
}

extension MainWindowController {
    /// File › New Message, the list header's New Message and the rail's: shows the New Message pane over the
    /// conversation card with the cursor in its To field. Choosing one person goes to `openDirectMessage`, the one path
    /// that reuses an existing direct chat; several create a private, encrypted group inviting them. The pane closes
    /// on Escape, when the window shows another conversation or account, and when the account is locked.
    func showNewMessage(in session: AccountSession) {
        closeNewMessage()
        let people = PeopleSuggestionsModel(finder: session.surface.admin.people(for: session.capabilities.current), time: parts.time)
        let group = CreateRoomModel(creator: session.surface.forms.creator, offer: session.creationOffer, time: parts.time)
        let photos = SuggestionPhotoSource(readers: session.surface.readers, images: session.avatars)
        let pane = NewMessagePaneController(people: people, group: group, server: session.surface.account.userId.server.rawValue, photos: photos)
        pane.onRequest = { [weak self, weak session, weak pane] request in
            guard let self, let session, let pane, self.newMessage?.pane === pane, self.session === session else {
                return
            }
            self.answer(request, in: session)
        }
        newMessage = NewMessagePresence(pane: pane, photos: photos, account: session.surface.key, over: session.shownRoom)
        conversationCard.overlayCoversCard = true
        conversationCard.slots.fill(.overlay, with: pane)
        conversationCard.view.layoutSubtreeIfNeeded()
        pane.focus()
    }

    /// Does what the pane asked.
    private func answer(_ request: NewMessageRequest, in session: AccountSession) {
        switch request {
        case .cancel:
            closeNewMessage()
        case .directChat(let user):
            closeNewMessage()
            openDirectMessage(with: user, in: session)
        case .groupCreated(let room):
            closeNewMessage()
            guard session.drawsInWindow else {
                return
            }
            session.show(room, anchor: .liveEnd, thread: .main)
            parts.recording.record(.navigated(.room(session.surface.key, room)))
        }
    }

    /// Takes the New Message pane down, if one shows: the conversation it covered shows again, as it was.
    func closeNewMessage() {
        guard let shown = newMessage else {
            return
        }
        newMessage = nil
        shown.pane.picker.panel.releasePhotos()
        shown.photos.releaseAll()
        conversationCard.slots.clear(.overlay)
        conversationCard.overlayCoversCard = false
    }

    /// Closes the New Message pane when the window moved on from where it opened: another account or conversation is
    /// shown, or the account is locked.
    func closeNewMessageIfMovedOn() {
        guard let shown = newMessage else {
            return
        }
        guard let session, session.surface.key == shown.account, session.shownRoom == shown.over, lockedSlots.state == .active else {
            closeNewMessage()
            return
        }
    }
}

/// The pictures of New Message's suggestions: the one the server's directory named, else the one the account's stored
/// member events give the person (a room they share), through the account's avatar images.
@MainActor
final class SuggestionPhotoSource: SuggestionPhotos {
    /// The account's readers.
    private let readers: ReaderPool
    /// The account's avatar images.
    private let images: any RoomAvatarImages
    /// The reads of stored pictures.
    private let tasks = ModelTasks()
    /// The last token's number.
    private var last = 0
    /// The live subscriptions.
    private var live: [SuggestionPhotoToken: MediaInterestToken] = [:]
    /// The subscriptions still reading the stored picture.
    private var reading: Set<SuggestionPhotoToken> = []

    /// Pictures read from `readers` and fetched through `images`.
    init(readers: ReaderPool, images: any RoomAvatarImages) {
        self.readers = readers
        self.images = images
    }

    /// Subscribes to `known`, or to the stored picture of `user` once read.
    func subscribe(_ user: UserId, known: MxcUri?, pixels: Int, deliver: @escaping (CGImage) -> Void) -> SuggestionPhotoToken {
        last += 1
        let token = SuggestionPhotoToken(last)
        if let known {
            live[token] = images.subscribe(known, pixels: pixels, deliver: deliver)
            return token
        }
        reading.insert(token)
        let readers = readers
        tasks.spawn { [weak self] in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in
                try StoredMemberNames.profile(of: user, preferring: nil, in: snapshot)
            }.value
            guard let self, self.reading.remove(token) != nil, let uri = stored?.photo.uri else {
                return
            }
            self.live[token] = self.images.subscribe(uri, pixels: pixels, deliver: deliver)
        }
        return token
    }

    /// Releases `token`'s subscription, or drops the read still on its way.
    func release(_ token: SuggestionPhotoToken) {
        reading.remove(token)
        if let interest = live.removeValue(forKey: token) {
            images.release(interest)
        }
    }

    /// Releases everything.
    func releaseAll() {
        reading.removeAll()
        for interest in live.values {
            images.release(interest)
        }
        live.removeAll()
    }
}
