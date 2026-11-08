package import FabricCore
package import FabricJSON

/// The device mark Fabric writes into `m.key_backup` beside its own `enabled: false` (DESIGN.md 3.14.12): the member
/// `app.fabric.disabled_by` naming the device that turned backup off. The settings read it to tell a choice made on this
/// Mac from one another device made, which gets its own help line. Turning backup on removes the mark, so a later
/// `enabled: false` from a client that keeps unknown members carries no stale mark. Only `enabled` is the preference
/// (EI 1.27); the mark never decides whether backup runs.
///
/// ```swift
/// let content = KeyBackupWriterMark.marking(object, .disabled, by: own.device)
/// KeyBackupWriterMark.isMarked(content, by: own.device) // true
/// ```
package enum KeyBackupWriterMark {
    /// `app.fabric.disabled_by`.
    package static let member: JSONKey = "app.fabric.disabled_by"

    /// `content` as `device` writes `preference`: `disabled` names `device`, `enabled` removes any mark.
    package static func marking(_ content: JSONObject, _ preference: BackupPreferenceValue, by device: DeviceId) -> JSONObject {
        var marked = content
        switch preference {
        case .disabled: marked[member] = .string(device.rawValue)
        case .enabled: marked[member] = nil
        }
        return marked
    }

    /// Whether `content` carries `device`'s mark.
    package static func isMarked(_ content: JSONObject, by device: DeviceId) -> Bool {
        content[member] == .string(device.rawValue)
    }
}
