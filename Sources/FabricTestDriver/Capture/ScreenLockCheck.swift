internal import CoreGraphics
internal import FabricTestChannel
internal import Foundation

/// Whether the login session's screen is locked (the owner's screen locked at 16:46 on 2026-10-28 and every interface
/// step then timed out). A locked screen shows no window, no banner and no System Settings page, so every interface
/// step and every capture checks it first and answers `screenLocked` at once instead of waiting.
enum ScreenLockCheck {
    /// The session's state now, from the window server's session dictionary.
    static func current() -> ScreenState {
        state(of: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    /// The state a session dictionary describes: locked while `CGSSessionScreenIsLocked` is true or the session is not
    /// on the console; a missing dictionary (no window-server session) reads as unlocked, so the step that follows
    /// reports what it cannot find instead.
    static func state(of session: [String: Any]?) -> ScreenState {
        guard let session else {
            return .unlocked
        }
        if (session[lockedKey] as? Bool) == true || (session[lockedKey] as? Int) == 1 {
            return .locked
        }
        if (session[consoleKey] as? Bool) == false || (session[consoleKey] as? Int) == 0 {
            return .locked
        }
        return .unlocked
    }

    /// What the owner does when the screen is locked.
    static let instruction = "The screen is locked, so no interface step or screen capture can run. Unlock the Mac "
        + "and keep it awake (the runner holds `caffeinate -d -i` for the run), then start the run again."

    /// The session key that is true while the screen is locked.
    static let lockedKey = "CGSSessionScreenIsLocked"
    /// The session key that is false while another user's session owns the console.
    static let consoleKey = "kCGSSessionOnConsoleKey"
}
