package import AppKit
internal import CoreServices

/// Why AppKit asks a role to terminate (PN 1.2.4), read from the quit Apple event that carries the request: the system
/// ending the session, or a request to quit Fabric.
///
/// Both roles run one executable under one bundle identifier, so a quit addressed to "Fabric" (a script's
/// `tell application id … to quit`, the Dock, Activity Monitor) can reach either process. loginwindow's quit event at
/// log out, restart and shut down names its reason in `kAEQuitReason`; the Quit menu item sends no event at all.
///
/// ```swift
/// switch TerminationRequest.current() {
/// case .sessionEnds: stopWithoutAsking()
/// case .quitFabric: askThenQuit()
/// }
/// ```
package enum TerminationRequest: Sendable, Equatable {
    /// The session ends: log out, restart or shut down. Nothing may ask the user or hold the session's end up.
    case sessionEnds
    /// A request to quit Fabric: the Quit menu item, the Dock, a script, Activity Monitor.
    case quitFabric

    /// The request AppKit is handling now, inside `applicationShouldTerminate`: the current Apple event's quit reason,
    /// or `quitFabric` when no event carries one.
    @MainActor
    package static func current() -> TerminationRequest {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return of(reason: event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue)
    }

    /// The request a quit reason code names: one of loginwindow's log out, restart and shut down codes is the end of
    /// the session; no code, or any other, is a request to quit Fabric.
    package static func of(reason: OSType?) -> TerminationRequest {
        guard let reason, sessionEndReasons.contains(reason) else {
            return .quitFabric
        }
        return .sessionEnds
    }

    /// `kAELogOut`, `kAEReallyLogOut`, `kAEShowRestartDialog`, `kAEShowShutdownDialog`, `kAERestart`, `kAEShutDown`.
    package static let sessionEndReasons: Set<OSType> = [
        OSType(kAELogOut), OSType(kAEReallyLogOut), OSType(kAEShowRestartDialog), OSType(kAEShowShutdownDialog), OSType(kAERestart),
        OSType(kAEShutDown),
    ]
}
