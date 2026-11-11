import Foundation
import ScreenCaptureKit
import Synchronization

/// A picker observer that counts the starts it heard failed.
final class StartFailures: NSObject, SCContentSharingPickerObserver, Sendable {
    /// The failures so far.
    private let failures = Mutex(0)

    /// The number of failed starts heard.
    var count: Int {
        failures.withLock { $0 }
    }

    /// No pick is cancelled here.
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {}

    /// No content is chosen here.
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {}

    /// Counts the failed start.
    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        failures.withLock { $0 += 1 }
    }
}
