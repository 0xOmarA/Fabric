import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import Testing

/// The inputs to the live privacy and device rows. SettingsPaneRowsTests exercises the controls they offer.
struct SecuritySettingsRowsTests {
    /// Fabric backs up only to a known version this Mac trusts while the stored choice is not `disabled`, and the
    /// pending count tells "backing up" from "up to date".
    @Test func keyBackupRunsOnlyToATrustedKnownVersionNotTurnedOff() throws {
        let authData = JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))]))
        let known = BackupVersionKnowledge.known(try KnownBackupVersion(version: try BackupVersion("1"), rawAuthData: authData.encoded()))
        let generation = try BackupGeneration(1)
        func state(_ version: BackupVersionKnowledge, _ trust: BackupTrustCode, _ preference: FabricE2EE.BackupPreference) -> BackupState {
            BackupState(version: version, trust: trust, generation: generation, preference: preference)
        }

        let trusted = KeyBackupActivity(state(known, .signedByMaster, .unset)) { 0 }
        let pending = KeyBackupActivity(state(known, .keyMatchesTrustedKey, .enabled)) { 120 }
        var unnecessaryReads = 0
        func count() -> Int {
            unnecessaryReads += 1
            return 120
        }
        let untrusted = KeyBackupActivity(state(known, .untrusted, .enabled), pendingUploads: count)
        let turnedOff = KeyBackupActivity(state(known, .signedByMaster, .disabled), pendingUploads: count)
        let absent = KeyBackupActivity(state(.confirmedAbsent, .notApplicable, .enabled), pendingUploads: count)

        #expect(trusted == .upToDate)
        #expect(pending == .backingUp(remaining: 120))
        #expect(untrusted == .notBackingUp)
        #expect(turnedOff == .notBackingUp)
        #expect(absent == .notBackingUp)
        #expect(unnecessaryReads == 0)
    }

    /// Device glyphs come from the words of the display name: phones and tablets take the phone, Mac laptops the
    /// laptop, anything else (unnamed included) the desktop.
    @Test func deviceGlyphFollowsTheDisplayName() {
        let names: [(String?, DeviceGlyph)] = [
            ("Element on Pixel 8", .phone), ("Ava's iPad", .phone), ("Fabric on MacBook Air", .laptop), ("Work laptop", .laptop),
            ("Fabric on Studio", .desktop), (nil, .desktop),
        ]

        let glyphs = names.map { DeviceGlyph(name: $0.0) }

        #expect(glyphs == names.map(\.1))
    }
}
