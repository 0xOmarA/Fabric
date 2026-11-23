package import FabricMedia
internal import FabricPresentation

/// Originals the account is fetching and decrypting for a viewer or file action.
@MainActor
package final class OriginalMediaActivity {
    /// Each original stays active while any operation is preparing it.
    private var work: [MediaResourceKey: Int] = [:]
    /// Only the transition into or out of preparation affects control availability.
    private let observed = ObservedValue<Set<MediaResourceKey>>([])

    /// An account with no file operations in progress.
    package init() {}

    /// The originals that are still being prepared.
    package var pending: Set<MediaResourceKey> { observed.value }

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
