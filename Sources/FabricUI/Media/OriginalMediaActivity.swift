package import FabricMedia
internal import FabricPresentation

/// Originals the account is fetching and decrypting for a viewer or file action, and those the server said it no longer
/// has (N28M-20: the Files tab kept Save…, Copy Image and Share… on for a file the viewer called gone).
@MainActor
package final class OriginalMediaActivity {
    /// Each original stays active while any operation is preparing it.
    private var work: [MediaResourceKey: Int] = [:]
    /// Only the transition into or out of preparation affects control availability.
    private let observed = ObservedValue<Set<MediaResourceKey>>([])

    /// The originals the server answered "not found" for: no action on them can succeed.
    private let observedGone = ObservedValue<Set<MediaResourceKey>>([])

    /// An account with no file operations in progress.
    package init() {}

    /// The originals that are still being prepared.
    package var pending: Set<MediaResourceKey> { observed.value }

    /// The originals the server said it no longer has.
    package var gone: Set<MediaResourceKey> { observedGone.value }

    /// Remembers that the server no longer has `original`.
    func noteGone(_ original: MediaResourceKey) {
        guard !observedGone.value.contains(original) else { return }
        observedGone.value.insert(original)
    }

    /// Remembers another operation waiting for `original`.
    func begin(_ original: MediaResourceKey) {
        work[original, default: 0] += 1
        if work[original] == 1 {
            observed.value.insert(original)
        }
    }

    /// Stops withholding actions when the last operation finishes or is interrupted.
    func finish(_ original: MediaResourceKey) {
        guard let count = work[original] else { return }
        if count == 1 {
            work[original] = nil
            observed.value.remove(original)
        } else {
            work[original] = count - 1
        }
    }
}
