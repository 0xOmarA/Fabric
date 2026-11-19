internal import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
package import FabricProtocol
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricUI

/// A one-to-one conversation's person's presence as the header draws it (DESIGN.md 3.7.1 item 2, C29): the state their
/// latest report gives. Their status message is not the header's: Slack's DM header shows none, and the profile shows it.
nonisolated package struct PeerPresence: Sendable, Equatable {
    /// `presence`, when reported.
    package let state: PresenceState?

    /// A presence of `state`.
    package init(state: PresenceState?) {
        self.state = state
    }
}

/// Follows one person's presence while their one-to-one conversation is shown: wakes `changed` after each report of
/// theirs that differs from the last (the account's typing and other people's reports wake the relay too, and are let
/// through only when this person's entry changed). Showing the conversation asks the server for the person's presence
/// (`GET /presence/{userId}/status`, `presence.md`, C29), so a person sync has not reported, or reported long ago, shows
/// what the server holds now; and while the conversation stays shown it asks again whenever the person's latest report
/// (from sync or from a read) is `refreshAfter` old, so a state sync never updates (an "online" whose end no server
/// sends) does not stay on screen for as long as the conversation is open. A newer report pushes the next read back.
/// The answers arrive through the same relay. A guest asks nothing.
@MainActor
final class PeerPresenceWatch {
    /// How old the person's latest report may grow while shown before the server is asked again: five minutes, the
    /// idle time after which a server reports an online person away.
    static let refreshAfter = Duration.seconds(300)

    /// The person.
    let peer: UserId
    /// Their account.
    let account: AccountKey
    /// The listener and the reads, counted in the account feed's census, so a scene at rest has heard every report.
    private let tasks: ModelTasks

    /// Follows `peer` in `session`'s account.
    init(peer: UserId, session: AccountSession, changed: @escaping @MainActor () -> Void) {
        self.peer = peer
        account = session.surface.key
        tasks = ModelTasks(census: session.surface.feed.census)
        let relay = session.surface.ephemeral
        let changes = relay.changes()
        let initial = relay.snapshot().presence[peer]
        let reads = session.surface.presence
        let time = session.surface.time
        let clock = OpenedClock.continuous(of: time).counted(in: session.surface.feed.census)
        tasks.spawn {
            var asked = time.continuousNow
            guard await reads.refresh(peer) != .notOffered else {
                return
            }
            while true {
                let latest = relay.snapshot().presence[peer]?.received
                let due = max(latest ?? asked, asked).advanced(by: Self.refreshAfter)
                let now = time.continuousNow
                guard now >= due else {
                    do throws(CancellationError) {
                        try await clock.sleep(for: now.duration(to: due))
                    } catch {
                        return
                    }
                    continue
                }
                asked = now
                _ = await reads.refresh(peer)
            }
        }
        tasks.spawn {
            var last = initial
            for await _ in changes {
                let now = relay.snapshot().presence[peer]
                if now != last {
                    last = now
                    changed()
                }
            }
        }
    }
}

/// The pictures the conversation header draws (DESIGN.md 3.7.1 item 2, 3.7.2's facepile): each `mxc:` URI the header
/// wants is subscribed once from the account's avatar source and kept while it is wanted; a delivery calls `delivered`,
/// so the header shows the picture in place of the monogram.
@MainActor
final class HeaderAvatarImages {
    /// The pixels each picture is decoded for: the 24 pt person at 2×, which the 20 pt faces fit in.
    static let pixels = 48

    /// The pictures decoded so far.
    private(set) var images: [MxcUri: CGImage] = [:]
    /// The subscriptions, by picture.
    private var subscriptions: [MxcUri: Subscription] = [:]
    /// Distinguishes successive requests for the same URI.
    private var nextRequest: UInt64 = 0
    /// The source subscribed from: the shown account's.
    private weak var source: (any RoomAvatarImages)?
    /// Called after a picture was delivered.
    var delivered: () -> Void = {}

    /// Keeps exactly `wanted` subscribed from `source`, releasing the pictures no longer wanted. A change of source (another
    /// account's, or a new one after the old went away) gives every subscription back to the source it came from while
    /// that source lives, and forgets them all: no token of one source is ever released to another, whose own
    /// subscriptions it would end, and every picture still wanted is subscribed again from the new source.
    func want(_ wanted: Set<MxcUri>, from source: any RoomAvatarImages) {
        if self.source !== source {
            clear()
        }
        self.source = source
        release(Set(subscriptions.keys).subtracting(wanted), from: source)
        for uri in wanted where subscriptions[uri] == nil {
            images[uri] = source.keptPhoto(uri)
            nextRequest &+= 1
            let request = nextRequest
            let token = source.subscribe(uri, pixels: Self.pixels) { [weak self] image in
                guard let self, self.subscriptions[uri]?.request == request else {
                    return
                }
                self.images[uri] = image
                self.delivered()
            }
            subscriptions[uri] = Subscription(token: token, request: request)
        }
    }

    /// Gives back all subscriptions and drops the pictures that belonged to them.
    func clear() {
        if let source {
            release(Set(subscriptions.keys), from: source)
        }
        subscriptions = [:]
        images = [:]
        source = nil
    }

    /// Releases `uris` from `source`.
    private func release(_ uris: Set<MxcUri>, from source: any RoomAvatarImages) {
        for uri in uris {
            if let subscription = subscriptions.removeValue(forKey: uri) {
                source.release(subscription.token)
            }
            images[uri] = nil
        }
    }

    /// A photo request and its token in the account's source.
    private struct Subscription {
        /// The token to give back to the source.
        let token: MediaInterestToken
        /// The request number a delivery must match.
        let request: UInt64
    }
}
