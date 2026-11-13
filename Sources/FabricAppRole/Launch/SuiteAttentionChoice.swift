package import FabricPlatform

/// Whether a test copy stands in for the person at the Mac (`FABRIC_SUITE_ATTENTION=attended|idle`), so an acceptance
/// row can check what the app does while someone reads a conversation (the read receipt, `m.fully_read`, the unread
/// count going down) and what stops once nobody does, without making the copy the active application, which would take
/// the keyboard from the person working at the Mac.
///
/// Only a suite bundle reads the setting (`AppLaunchOptions.read`), and only on a data root of its own: a production
/// bundle, or a suite bundle on the channel's root, reads the facts as observed whatever its environment says. The
/// value can be switched while the app runs through the acceptance driver's socket (`attention <pid> attended|idle`),
/// which only a copy started with the setting answers.
nonisolated package enum SuiteAttentionChoice: Sendable, Equatable {
    /// The facts as AppKit, the session and the system's input report them: every production bundle, and a suite
    /// bundle without the setting, with an unknown value, or on the channel's root.
    case observed
    /// A stand-in starting at this value.
    case standIn(SuiteAttendance)

    /// The choice `value` names for a run on `root`.
    package init(_ value: String?, root: AppDataRoot) {
        guard case .folder = root, let value, let attendance = SuiteAttendance(rawValue: value) else {
            self = .observed
            return
        }
        self = .standIn(attendance)
    }

    /// The reading of a process started with this choice: a new stand-in at its first value, which the role's entry
    /// point hands to the window, the input idle source and the driver's socket alike.
    package func reading() -> AttentionReading {
        switch self {
        case .observed: .observed
        case .standIn(let attendance): .standIn(SuiteAttention(attendance))
        }
    }
}
