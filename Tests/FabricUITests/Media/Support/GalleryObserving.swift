import FabricUI

/// Suspends until `condition` holds, woken by the model's own update callback rather than by polling a clock.
///
/// The check and the registration of the callback happen on the main actor without a suspension between them, so
/// a change cannot slip in unobserved; the callback clears itself before it resumes the waiter, so a second
/// change before the waiter runs cannot resume it twice. A test uses it for changes no frame is needed for,
/// such as an eviction or the end of a history request, and drives frames with `GalleryFrames` for the rest.
@MainActor
func waitUntil(_ model: GalleryModel, _ condition: @escaping @MainActor () -> Bool) async {
    while !condition() {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            model.onUpdate = { [model] in
                model.onUpdate = nil
                continuation.resume()
            }
        }
    }
}
