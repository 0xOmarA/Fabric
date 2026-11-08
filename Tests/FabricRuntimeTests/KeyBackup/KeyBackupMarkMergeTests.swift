import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricSync
import Testing

/// The `m.key_backup` content the runtime's `SharedDocumentSecretEditor` writes (DESIGN.md 3.14.12, EI 1.27): turning
/// backup off names this device in `app.fabric.disabled_by`, and turning it on removes whichever device's mark the latest
/// copy holds, keeping every other member. `KeyBackupPatch`'s own merge keeps unknown members, so only the editor drops
/// the stale mark; a write that kept it would tell the next reader that a device turned backup off while it is on.
struct KeyBackupMarkMergeTests {
    /// This Mac's device.
    static let device = try! DeviceId("THISMAC")

    /// The editor of the account's documents, over a server that is never reached: merging sends nothing.
    static func editor() throws -> SharedDocumentSecretEditor {
        SharedDocumentSecretEditor(
            editor: SharedDocumentEditor(
                account: try UserId("@noor:example.org"), accountKey: try AccountKey("0123456789abcdef0123456789abcdef"), sender: UnreachableServer()),
            device: device)
    }

    /// Turning backup on over another device's `enabled: false` and its mark writes `enabled: true` with the mark gone
    /// and the other members kept; turning it off over `enabled: true` writes `enabled: false` with this Mac's mark.
    @Test func turningBackupOnRemovesTheMarkAndOffWritesThisMacs() throws {
        // Arrange
        let editor = try Self.editor()
        let offElsewhere: JSONObject = ["enabled": false, "app.fabric.disabled_by": "OTHERMAC", "com.example.note": "kept"]
        let on: JSONObject = ["enabled": true, "com.example.note": "kept"]

        // Act
        let enabling = editor.merge(.keyBackup(.enabled), onto: .present(offElsewhere))
        let disabling = editor.merge(.keyBackup(.disabled), onto: .present(on))

        // Assert
        #expect(enabling == .write(DocumentWrite(content: ["enabled": true, "com.example.note": "kept"])))
        #expect(disabling == .write(DocumentWrite(content: ["enabled": false, "com.example.note": "kept", "app.fabric.disabled_by": "THISMAC"])))
    }
}
