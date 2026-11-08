/// Where the Key backup checkbox stands (DESIGN.md 3.14.12).
nonisolated package enum KeyBackupToggleState: Sendable, Equatable {
    /// Nothing is asked.
    case idle
    /// Unchecking asked "Turn Off Key Backup?" and waits for the answer [S30].
    case askingToTurnOff
}

/// What the Key backup checkbox does (3.14.12): checking runs `enableBackup` (the recovery-key prompt follows when one
/// is needed); unchecking first asks "Turn Off Key Backup?" in the HIG order, and only Turn Off runs
/// `SecurityAction.disableBackup`, which writes `{"enabled": false}`. Cancel sends nothing and the box stays checked.
///
/// ```swift
/// let toggle = KeyBackupToggle(actions: actions)
/// toggle.set(false)          // asks
/// toggle.confirmTurnOff()    // runs disableBackup
/// ```
@MainActor
package final class KeyBackupToggle: StateModel<KeyBackupToggleState> {
    /// The pane's one running action.
    private let actions: SecurityActionModel

    /// A toggle that runs its actions through `actions`.
    package init(actions: SecurityActionModel) {
        self.actions = actions
        super.init(.idle)
    }

    /// The user set the checkbox to `on`.
    package func set(_ on: Bool) {
        if on {
            actions.begin(.enableBackup)
        } else {
            move(to: .askingToTurnOff)
        }
    }

    /// Turn Off: runs `disableBackup`.
    package func confirmTurnOff() {
        guard state == .askingToTurnOff else {
            return
        }
        move(to: .idle)
        actions.begin(.disableBackup)
    }

    /// Cancel: nothing is sent.
    package func cancelTurnOff() {
        move(to: .idle)
    }
}
