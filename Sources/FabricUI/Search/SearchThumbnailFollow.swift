package import AppKit
package import FabricMedia

/// What a search tile does with each state of its thumbnail's subscription (the results' Photos and Files tiles, the
/// search field's recent photos): it shows a decoded still and stops, stops at a failure only the person can undo (the
/// file is too large to load on its own, the bytes are damaged or in a format that cannot be shown), and otherwise keeps
/// the subscription, so the repository, which retries a failed fetch only while someone holds interest in it, tries
/// a passing failure again at its backoff or after the network comes back and the tile fills in.
///
/// ```swift
/// following: for await state in subscription.states {
///     switch SearchThumbnailStep.after(state) {
///     case .show(let image): show(image); break following
///     case .stop: break following
///     case .keepFollowing: continue
///     }
/// }
/// ```
nonisolated package enum SearchThumbnailStep {
    /// Show this picture; the subscription has done its work.
    case show(CGImage)
    /// Keep the subscription and wait for the next state.
    case keepFollowing
    /// Let the subscription go: nothing more will come without the person.
    case stop

    /// The step after `state`.
    package static func after(_ state: MediaFetchState) -> SearchThumbnailStep {
        switch state {
        case .ready(.still(let decoded)):
            .show(decoded.image)
        case .failed(_, .onUserAction):
            .stop
        case .failed(_, .at), .failed(_, .afterNetworkChange), .ready(.animated), .ready(.file), .idle, .queued, .downloading, .verifying,
            .decoding:
            .keepFollowing
        }
    }
}
