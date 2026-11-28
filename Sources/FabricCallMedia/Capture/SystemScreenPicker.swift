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
/// Recording permission first. `ScreenSharingActivity` keeps the picker active while a pick waits or a share runs, so a
/// pick that ends in any way leaves it as the running shares need it. This object observes the picker from the first
/// pick on: a choice for a new share is registered with the engine (`registerScreenContent`) and the waiting pick
/// returns the selection that names it; content the user changes from the menu bar item for a running stream reaches
/// that stream's capture, at its new size; a choice that arrives while no pick waits and no stream names it is
/// dropped, never registered. One pick waits at a time; the picker's observer callbacks may arrive on any thread: a
/// choice is handed to the main actor, a cancel or a failure ends the wait through its resumer at once.
///
/// ```swift
/// if case .picked(let selection) = await picker.pick() { _ = await calls.change(.startSharing(selection), in: room) }
/// ```
@MainActor
package final class SystemScreenPicker: NSObject, SCContentSharingPickerObserver {
    /// Registers the chosen content and names it.
    private let register: (SCContentFilter) -> ScreenShareSelection
    /// The picker's activity and the running captures.
    private let sharing: ScreenSharingActivity
    /// The resumer of the pick waiting for the user, if one is.
    nonisolated private let waiting = Mutex<TrackedResumer<ScreenPick, Never>?>(nil)
    /// Whether this object observes the system's picker; it stays the observer once it is, for the running streams'
    /// updates.
    private var observing = false

    /// A picker registering what the user picks with `engine`, whose `sharing` keeps the picker active.
    package convenience init(engine: WebRTCCallEngine) {
        self.init(sharing: engine.sharing) { filter in
            engine.registerScreenContent(filter)
        }
    }

    /// A picker over `sharing`'s picker, registering the chosen content through `register`.
    package init(sharing: ScreenSharingActivity, register: @escaping (SCContentFilter) -> ScreenShareSelection) {
        self.sharing = sharing
        self.register = register
        super.init()
    }

    /// Whether a pick waits for the user.
    package var isWaiting: Bool {
        waiting.withLock { $0 != nil }
    }

    /// Shows the picker and returns once the user chose content or closed it; `unavailable` when a pick is already
    /// waiting or the system could not show the picker.
    package func pick() async -> ScreenPick {
        guard waiting.withLock({ $0 == nil }) else {
            return .unavailable
        }
        let picker = sharing.picker
        if !observing {
            picker.add(self)
            observing = true
        }
        sharing.pickBegan()
        let answer = await ExternalWait.wait(on: "calls.screenPicker") { (resumer: TrackedResumer<ScreenPick, Never>) in
            waiting.withLock { $0 = resumer }
            picker.present()
        }
        sharing.pickEnded()
        return answer
    }

    /// The user's choice, on the main actor: content for the running stream `stream` goes to its capture; content for
    /// a new share is registered and ends the waiting pick; anything else is dropped.
    package func chose(_ filter: SCContentFilter, for stream: ObjectIdentifier?) {
        if let stream {
            sharing.retarget(stream, to: filter)
            return
        }
        guard isWaiting else {
            return
        }
        end(.picked(register(filter)))
    }

    /// The user closed the picker.
    nonisolated package func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else {
            return
        }
        end(.cancelled)
    }

    /// The user chose content for a new share, or changed the running share's content from the system's menu bar item.
    nonisolated package func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        let choice = PickerChoice(filter: filter, stream: stream.map(ObjectIdentifier.init))
        performSelector(onMainThread: #selector(chose(_:)), with: choice, waitUntilDone: false)
    }

    /// A choice handed to the main thread.
    @objc private func chose(_ choice: PickerChoice) {
        chose(choice.filter, for: choice.stream)
    }

    /// The system could not show the picker.
    nonisolated package func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        Log.voip.notice("the screen picker could not be shown: \(cases: error)")
        end(.unavailable)
    }

    /// Ends the waiting pick with `answer`.
    nonisolated package func end(_ answer: ScreenPick) {
        let resumer = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        _ = resumer?.resume(returning: answer)
    }
}

/// One choice of the picker's observer, carried to the main thread.
private final class PickerChoice: NSObject {
    /// The chosen content.
    let filter: SCContentFilter
    /// The running stream it is for, if any.
    let stream: ObjectIdentifier?

    /// A choice of `filter` for `stream`.
    init(filter: SCContentFilter, stream: ObjectIdentifier?) {
        self.filter = filter
        self.stream = stream
    }
}

/// The stand-in feed's picker (`CaptureAccessPolicy.standInFeed`): Share My Screen picks the drawn shared window at once,
/// with no system picker and no screen recording, so a look reaches what follows a pick on one Mac.
@MainActor
package final class StandInScreenPicker {
    /// The engine that holds the stand-in's selection.
    private let engine: WebRTCCallEngine

    /// The stand-in picker of `engine`.
    package init(engine: WebRTCCallEngine) {
        self.engine = engine
    }

    /// The drawn shared window, picked.
    package func pick() async -> ScreenPick {
        .picked(engine.registerStandInScreen())
    }
}
