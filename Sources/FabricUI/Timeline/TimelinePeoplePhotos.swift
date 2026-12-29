package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation

/// The people's pictures a timeline shows (DESIGN.md C28, Slack's message rows): the photo of each sender whose run's
/// first row is shown, of the account on its own echoes, of the repliers on a replies bar, of the person in a direct
/// conversation's intro and of the people a Seen by list names. Each picture the shown rows want is subscribed once
/// from the shown account's avatar source at the pixels its side needs, and released once no shown row wants it, so
/// the pictures follow the rows as they come and go; a person without a picture, or whose picture has not arrived yet,
/// keeps Slack's default avatar.
///
/// ```swift
/// let photos = TimelinePeoplePhotos(source: windowPhotos)
/// photos.want(TimelinePeoplePhotos.wanted(by: rows, intro: intro))
/// avatar.show(photos.content(of: header.senderAvatar, user: header.sender.rawValue))
/// ```
@MainActor
package final class TimelinePeoplePhotos {
    /// The pixels a row's 36 pt avatar, a replier's 24 pt face and a Seen by row's 20 pt face are decoded for: the 36 pt
    /// side at 2x.
    package static let rowPixels = 72
    /// Shared decode size for the call portrait and the smaller conversation and invitation portraits.
    package static let introPixels = 200

    /// Where pictures are subscribed from: the window's source, which sends them to the shown account.
    package let source: any RoomAvatarImages
    /// The pictures decoded so far.
    package private(set) var images: [PersonPhoto: CGImage] = [:]
    /// The component observations, by picture. The viewport owns which pictures are wanted.
    private var pictures: [PersonPhoto: PersonPicture] = [:]
    /// The pictures an open menu wants beside the rows' (the Seen by list's people).
    private var menuWants: Set<PersonPhoto> = []
    /// The pictures the Seen by sheet showing wants: those of every row it holds.
    private var sheetWants: Set<PersonPhoto> = []
    /// The pictures the rows want now.
    private var rowWants: Set<PersonPhoto> = []
    /// Called after a picture was delivered, with the picture.
    package var onPhoto: (PersonPhoto) -> Void = { _ in }

    /// Pictures subscribed from `source`.
    package init(source: any RoomAvatarImages) {
        self.source = source
    }

    /// The pictures subscribed now (tests and diagnostics).
    package var subscribed: Set<PersonPhoto> {
        Set(pictures.keys)
    }

    /// What an avatar of `user` shows: their picture `uri` decoded at `pixels` once it arrived, else the default avatar.
    package func content(of uri: MxcUri?, user: String, pixels: Int = rowPixels) -> AvatarContent {
        Self.content(of: uri, user: user, pixels: pixels, in: images)
    }

    /// What an avatar of `user` shows among the decoded `photos`: their picture `uri` at `pixels`, else the default avatar.
    package static func content(of uri: MxcUri?, user: String, pixels: Int = rowPixels, in photos: [PersonPhoto: CGImage]) -> AvatarContent {
        guard let uri, let image = photos[PersonPhoto(uri: uri, pixels: pixels)] else {
            return (try? UserId(user)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown
        }
        return .photo(image)
    }

    /// Keeps exactly `wanted` and the open menu's pictures subscribed, releasing the others.
    package func want(_ wanted: Set<PersonPhoto>) {
        rowWants = wanted
        update()
    }

    /// Keeps `wanted` subscribed for the menu that opened, until another menu wants others; an empty set lets them go.
    package func wantForMenu(_ wanted: Set<PersonPhoto>) {
        menuWants = wanted
        update()
    }

    /// Keeps `wanted` subscribed for the Seen by sheet showing, the pictures of every row it holds; an empty set lets
    /// them go when it closes.
    package func wantForSheet(_ wanted: Set<PersonPhoto>) {
        sheetWants = wanted
        update()
    }

    /// Releases every subscription and forgets every picture (another timeline is shown).
    package func releaseAll() {
        rowWants = []
        menuWants = []
        sheetWants = []
        update()
        images = [:]
    }

    /// Subscribes what is wanted and not held, and releases what is held and not wanted.
    private func update() {
        let wanted = rowWants.union(menuWants).union(sheetWants)
        for photo in Set(pictures.keys).subtracting(wanted) {
            pictures.removeValue(forKey: photo)?.cancel()
            images[photo] = nil
        }
        for photo in wanted where pictures[photo] == nil {
            let picture = PersonPicture()
            pictures[photo] = picture
            picture.changed = { [weak self] state in
                guard let self, let image = state.pixels else { return }
                images[photo] = image
                if case .photo = state {
                    onPhoto(photo)
                }
            }
            picture.observe(photo.uri, pixels: photo.pixels, from: source)
        }
    }

    /// The pictures `rows` and the conversation `intro` show: each run's first row's sender, the account on its echoes,
    /// the repliers of each replies bar, and the intro's person at the intro's size.
    package static func wanted(by rows: [TimelineItem], intro: TranscriptIntroState) -> Set<PersonPhoto> {
        var wanted: Set<PersonPhoto> = []
        for row in rows {
            for uri in photos(of: row) {
                wanted.insert(PersonPhoto(uri: uri, pixels: rowPixels))
            }
        }
        if case .known(let shown) = intro, shown.direct, let uri = shown.personAvatar {
            wanted.insert(PersonPhoto(uri: uri, pixels: introPixels))
        }
        return wanted
    }

    /// The pictures one row shows: its sender's on a run's first row, the account's on an echo that starts a run, its
    /// repliers', and on a poll showing its results the faces of its answers' voters.
    package static func photos(of row: TimelineItem) -> [MxcUri] {
        var uris: [MxcUri] = []
        if case .outgoing = row.content {
            if row.placement.run == .first, let own = row.placement.ownSender?.avatar {
                uris.append(own)
            }
            return uris
        }
        guard let header = TimelineRowHeader.header(of: row.content) else {
            return uris
        }
        if row.placement.run == .first, let sender = header.senderAvatar {
            uris.append(sender)
        }
        uris += header.replies?.repliers.compactMap(\.avatar) ?? []
        if case .poll(let poll) = row.content, poll.showsResults {
            uris += poll.answers.flatMap { (poll.faces[$0.id] ?? []).prefix(PollVoter.shownLimit) }.compactMap(\.avatar)
        }
        return uris
    }
}

/// One person's picture at one decoded size.
nonisolated package struct PersonPhoto: Sendable, Hashable {
    /// The picture.
    package let uri: MxcUri
    /// The pixels it is decoded for.
    package let pixels: Int

    package init(uri: MxcUri, pixels: Int) {
        self.uri = uri
        self.pixels = pixels
    }
}
