internal import FabricCore
package import FabricVoIP
package import Foundation
internal import os
package import ScreenCaptureKit
internal import Synchronization

/// What the user did in the system's screen picker.
nonisolated package enum ScreenPick: Sendable, Equatable {
    /// The user chose a screen or window; the selection names it to a capture plan.
    case picked(ScreenShareSelection)
    /// The user closed the picker without choosing.
    case cancelled
    /// The picker could not be shown, or another pick is already waiting for the user.
    case unavailable
}

/// The system's screen and window picker, `SCContentSharingPicker` (ES 1.6.6, DESIGN.md 3.25.6), for the call window's
/// Share My Screen and the restart of a call placed by sharing.
///
/// Choosing content in the system's picker is the consent to capture it, so nothing asks for the Screen & System Audio
/// Recording permission first. The picker is active only while a pick waits or a share runs: a closed or failed pick
/// deactivates it, and so does the capture's end (`ScreenShareCapturer.stop()`). While a share runs, the picker stays this
/// object's observer, so content the user changes from the system's menu bar item reaches the running stream (3.25.6). The chosen filter is registered with the engine on the main actor
/// (`registerScreenContent`) and the pick returns the selection that names it. One pick waits at a time; the picker's
/// observer callbacks may arrive on any thread: a choice is handed to the main thread with the filter, a cancel or a
/// failure ends the wait through its resumer at once.
///
/// ```swift
/// if case .picked(let selection) = await picker.pick() { _ = await calls.change(.startSharing(selection), in: room) }
/// ```
@MainActor
package final class SystemScreenPicker: NSObject, SCContentSharingPickerObserver {
    /// The engine the chosen content is registered with.
    private let engine: WebRTCCallEngine
    /// The resumer of the pick waiting for the user, if one is.
    nonisolated private let waiting = Mutex<TrackedResumer<ScreenPick, Never>?>(nil)

    /// A picker registering what the user picks with `engine`.
    package init(engine: WebRTCCallEngine) {
        self.engine = engine
        super.init()
    }

    /// Shows the picker and returns once the user chose content or closed it; `unavailable` when a pick is already
    /// waiting or the system could not show the picker.
    package func pick() async -> ScreenPick {
        guard waiting.withLock({ $0 == nil }) else {
            return .unavailable
        }
        let picker = SCContentSharingPicker.shared
        if !observing {
            picker.add(self)
            observing = true
        }
        picker.isActive = true
        let answer = await ExternalWait.wait(on: "calls.screenPicker") { (resumer: TrackedResumer<ScreenPick, Never>) in
            waiting.withLock { $0 = resumer }
            picker.present()
        }
        switch answer {
        case .picked: break
        case .cancelled, .unavailable: picker.isActive = false
        }
        return answer
    }

    /// Whether this object observes the system's picker; it stays the observer once it is, for the running stream's
    /// updates.
    private var observing = false

    /// The user's choice, on the main thread: registered with the engine, then the waiting pick ends with it.
    @objc private func picked(_ filter: SCContentFilter) {
        end(.picked(engine.registerScreenContent(filter)))
    }

    /// The user closed the picker.
    nonisolated package func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else {
            return
        }
        end(.cancelled)
    }

    /// The user chose content for a new share, or changed the running share's content from the system's menu bar item:
    /// the running stream captures the new content at once.
    nonisolated package func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard let stream else {
            performSelector(onMainThread: #selector(picked(_:)), with: filter, waitUntilDone: false)
            return
        }
        stream.updateContentFilter(filter) { error in
            if let error {
                Log.voip.notice("the shared content could not change: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The system could not show the picker.
    nonisolated package func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Log.voip.notice("the screen picker could not be shown: \(String(describing: error), privacy: .public)")
        end(.unavailable)
    }

    /// Ends the waiting pick with `answer`.
    nonisolated private func end(_ answer: ScreenPick) {
        let resumer = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        _ = resumer?.resume(returning: answer)
    }
}
