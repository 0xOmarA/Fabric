package import AppKit
package import FabricCore

/// The account-scoped photo data a picture can ask for. The owner retains the source for its account's lifetime.
@MainActor
package protocol PersonPictureSource: AnyObject {
    /// A decoded picture the source can show immediately while its request is in flight.
    func keptPhoto(_ uri: MxcUri) -> CGImage?
    /// Requests a decoded picture and returns the cancellation of this exact request.
    func requestPicture(_ uri: MxcUri, pixels: Int, deliver: @escaping (PersonPictureDelivery) -> Void) -> () -> Void
    /// Looks up a known person's address and returns the cancellation of that read.
    func lookupPicture(_ user: UserId, in room: RoomId?, deliver: @escaping (MxcUri?) -> Void) -> () -> Void
}

/// The result from a photo source. Recoverable failures can later deliver an image on the same observation.
package enum PersonPictureDelivery {
    /// Decoded pixels from the account's photo source.
    case ready(CGImage)
    /// The source could not load the picture.
    case failed
}

/// The meaningful visual and loading states shared by the view and the native menu adapter.
package enum PersonPictureState {
    /// No identity has arrived.
    case unknown
    /// A known identity with no picture address.
    case generated(UserId)
    /// A lookup or a photo request is in flight. Render the kept image if the source has one.
    case loading(UserId?, CGImage?)
    /// Loading failed. A kept image can remain visible for the same identity and address.
    case failed(UserId?, CGImage?)
    /// The current request delivered an image, or the producer supplied local pixels.
    case photo(UserId?, CGImage)

    /// The pixels, if any, for the current identity.
    package var pixels: CGImage? {
        switch self {
        case .unknown, .generated: nil
        case .loading(_, let image), .failed(_, let image): image
        case .photo(_, let image): image
        }
    }

    /// The current identity, retained when a photo arrives.
    package var user: UserId? {
        switch self {
        case .unknown: nil
        case .generated(let user): user
        case .loading(let user, _), .failed(let user, _), .photo(let user, _): user
        }
    }
}

/// One person's photo binding. Owns fallback, decode demand, delivery validity, and cancellation across reuse.
@MainActor
package final class PersonPicture {
    /// The current presentation.
    package private(set) var state: PersonPictureState = .unknown
    /// The observer of state changes, such as the picture view or an offscreen menu image.
    package var changed: (PersonPictureState) -> Void = { _ in }
    /// Incremented before cancellation so a synchronous late delivery cannot replace the next binding.
    private var generation: UInt64 = 0
    /// The cancellation of the current address lookup, if any.
    private var stopLookup: (() -> Void)?
    /// The cancellation of the current request, if any.
    private var stopRequest: (() -> Void)?

    /// An unbound picture.
    package init() {}

    /// Replaces the binding with a prepared state, cancelling previous work.
    package func show(_ state: PersonPictureState) {
        cancel()
        publish(state)
    }

    /// Binds the person at a measured size to this account. An absent address can be resolved by the source.
    package func show(
        _ user: UserId, photo: MxcUri?, in room: RoomId? = nil, from source: (any PersonPictureSource)?,
        size: PersonPictureSize, lookupIfMissing: Bool = true
    ) {
        observe(user, photo: photo, in: room, from: source, pixels: size.pixels, lookupIfMissing: lookupIfMissing)
    }

    /// Binds a person's address at a decode size supplied by a preloading collection.
    package func observe(
        _ user: UserId, photo: MxcUri?, in room: RoomId? = nil, from source: (any PersonPictureSource)?,
        pixels: Int, lookupIfMissing: Bool = true
    ) {
        cancel()
        let binding = generation
        guard let source else {
            publish(.generated(user))
            return
        }
        if let photo {
            load(photo, user: user, source: source, pixels: pixels, binding: binding)
        } else if lookupIfMissing {
            publish(.loading(user, nil))
            guard generation == binding else { return }
            let stop = source.lookupPicture(user, in: room) { [weak self, weak source] address in
                guard let self, let source, generation == binding else {
                    return
                }
                if let address {
                    load(address, user: user, source: source, pixels: pixels, binding: binding)
                } else {
                    publish(.generated(user))
                }
            }
            if generation == binding {
                stopLookup = stop
            } else {
                stop()
            }
        } else {
            publish(.generated(user))
        }
    }

    /// Preloads a known address for a visible collection. The collection projects each row's identity separately.
    package func observe(_ address: MxcUri, pixels: Int, from source: any PersonPictureSource) {
        cancel()
        load(address, user: nil, source: source, pixels: pixels, binding: generation)
    }

    /// Cancels demand while leaving the last drawn frame available to an offscreen view.
    package func cancel() {
        generation &+= 1
        let lookup = stopLookup
        let request = stopRequest
        stopLookup = nil
        stopRequest = nil
        lookup?()
        request?()
    }

    /// Keeps cached pixels for this request and invalidates a delivery when its binding ends.
    private func load(
        _ address: MxcUri, user: UserId?, source: any PersonPictureSource, pixels: Int, binding: UInt64
    ) {
        publish(.loading(user, source.keptPhoto(address)))
        guard generation == binding else {
            return
        }
        let stop = source.requestPicture(address, pixels: pixels) { [weak self] delivery in
            guard let self, generation == binding else {
                return
            }
            switch delivery {
            case .ready(let image): publish(.photo(user, image))
            case .failed: publish(.failed(user, state.pixels))
            }
        }
        if generation == binding {
            stopRequest = stop
        } else {
            stop()
        }
    }

    /// Stores and delivers the state under one main-actor turn.
    private func publish(_ state: PersonPictureState) {
        self.state = state
        changed(state)
    }

    /// Closing the owning view or menu releases its photo demand.
    isolated deinit {
        cancel()
    }
}

/// The role and point size of a person's picture. C28 and SM61 use different corner treatments.
nonisolated package enum PersonPictureSize: Equatable {
    /// A square in the C28 avatar radius table. Seats a compact or full-sized portrait.
    case avatar(CGFloat)
    /// A full profile portrait that fits the available content width up to SM61's measured cap.
    case profile(availableWidth: CGFloat)

    /// The square's side in points.
    package var side: CGFloat {
        switch self {
        case .avatar(let side): side
        case .profile(let width): max(min(PersonPictureTokens.profileMaximum, width - PersonPictureTokens.profileMargin), 0)
        }
    }

    /// The visible continuous corner radius.
    package var radius: CGFloat {
        switch self {
        case .avatar: PersonPictureTokens.radius(side: side)
        case .profile: PersonPictureTokens.profileRadius
        }
    }

    /// The corner's curve: the profile portrait's is circular, as Slack's CSS radius draws it.
    package var cornerCurve: CALayerCornerCurve {
        switch self {
        case .avatar: .continuous
        case .profile: .circular
        }
    }

    /// Decode demand at the component's supported backing scale.
    package var pixels: Int {
        Int((side * PersonPictureTokens.decodeScale).rounded())
    }
}

/// The measured sizes and radii of a person's picture (DESIGN.md C28 and SM61).
nonisolated package enum PersonPictureTokens {
    /// The square profile editor's portrait (DESIGN.md 3.24.2).
    package static let profileEditorSide: CGFloat = 64
    /// Settings' blocked and storage account rows, under their names (3.24.6 and 3.24.11).
    package static let settingsRowSide: CGFloat = 28
    /// The largest portrait in the sliding profile panel.
    package static let profileMaximum: CGFloat = 256
    /// The shared leading and trailing inset in the profile panel.
    package static let profileInset: CGFloat = 16
    /// The total margin to keep in the narrow profile panel.
    package static let profileMargin = 2 * profileInset
    /// The profile panel portrait's continuous corner.
    package static let profileRadius: CGFloat = 8
    /// Pictures are decoded at twice the point size.
    fileprivate static let decodeScale: CGFloat = 2

    /// Use the same gap for the away ring and the space around either corner mark.
    package static func markGap(side: CGFloat) -> CGFloat {
        side > 24 ? 2 : 1.5
    }

    package static func badgeSide(side: CGFloat) -> CGFloat {
        max(10, side * 40 / 100)
    }

    private typealias Sample = (side: CGFloat, points: CGFloat)
    private static let radii: [Sample] = [
        (14, 3.5), (16, 4), (18, 4.5), (20, 5), (24, 6), (28, 7),
        (32, 7.5), (36, 8), (40, 9), (72, 12), (96, 14),
    ]
    private static let dots: [Sample] = [
        (16, 5.5), (18, 7), (20, 8), (24, 9), (28, 10), (32, 11), (36, 12), (40, 13), (72, 18), (96, 22),
    ]

    package static func radius(side: CGFloat) -> CGFloat {
        interpolated(radii, at: side)
    }

    package static func presenceDot(side: CGFloat) -> CGFloat? {
        side >= dots[0].side ? interpolated(dots, at: side) : nil
    }

    /// Clamp outside the measured sizes. Between sizes round to the nearest half point.
    private static func interpolated(_ samples: [Sample], at side: CGFloat) -> CGFloat {
        var lower = samples[0]
        if side <= lower.side { return lower.points }
        for upper in samples.dropFirst() {
            if side <= upper.side {
                let fraction = (side - lower.side) / (upper.side - lower.side)
                let points = lower.points + (upper.points - lower.points) * fraction
                return (points * 2).rounded() / 2
            }
            lower = upper
        }
        return lower.points
    }
}
