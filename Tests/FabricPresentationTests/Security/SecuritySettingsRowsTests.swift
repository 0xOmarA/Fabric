import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import Testing

/// The inputs to the live privacy and device rows. SettingsPaneRowsTests exercises the controls they offer.
struct SecuritySettingsRowsTests {
    /// Fabric backs up only to a known version this Mac trusts while the stored choice is not `disabled`, and the
    /// pending count tells "backing up" from "up to date".
    @Test func keyBackupRunsOnlyToATrustedKnownVersionNotTurnedOff() throws {
        // Arrange
        let authData = JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(String(repeating: "A", count: 43)))]))
        let known = BackupVersionKnowledge.known(try KnownBackupVersion(version: try BackupVersion("1"), rawAuthData: authData.encoded()))
        let generation = try BackupGeneration(1)
        func state(_ version: BackupVersionKnowledge, _ trust: BackupTrustCode, _ preference: FabricE2EE.BackupPreference) -> BackupState {
            BackupState(version: version, trust: trust, generation: generation, preference: preference)
        }

        // Act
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

        // Assert
        #expect(trusted == .upToDate)
        #expect(pending == .backingUp(remaining: 120))
        #expect(untrusted == .notBackingUp)
        #expect(turnedOff == .notBackingUp)
        #expect(absent == .notBackingUp)
        #expect(unnecessaryReads == 0)
    }

    /// The own-device line (3.14.8): a named device with a supported method reads "“Work iPhone” wants to verify." with
    /// Verify…; without a name "Your other device"; with no supported method the line's own wording with Ignore, and the
    /// tooltip holds 3.14.7's whole sentence; the name is apart from the rest so only it truncates.
    @Test func ownDeviceRequestLineWordsFollowTheNameAndTheMethods() {
        // Arrange
        let name = "Work iPhone"

        // Act
        let supported = OwnDeviceRequestLine(deviceName: name, methods: .supported)
        let unnamed = OwnDeviceRequestLine(deviceName: nil, methods: .supported)
        let unsupported = OwnDeviceRequestLine(deviceName: name, methods: .unsupported)

        // Assert
        #expect(supported.sentence == "“Work iPhone” wants to verify.")
        #expect(supported.name == name)
        #expect(supported.rest == " wants to verify.")
        #expect(supported.action == .verify)
        #expect(supported.action.title == "Verify…")
        #expect(supported.help == "“Work iPhone” wants to verify.")
        #expect(supported.glyph == .phone)
        #expect(unnamed.sentence == "Your other device wants to verify.")
        #expect(unnamed.name == nil)
        #expect(unsupported.sentence == "“Work iPhone” wants to verify, but Fabric doesn't support its methods.")
        #expect(unsupported.action == .ignore)
        #expect(unsupported.help == "Your other device “Work iPhone” wants to verify, but it doesn't offer a method Fabric supports.")
        #expect(supported.restWithoutName == "Wants to verify.")
        #expect(supported.namelessForms == ["Wants to verify."])
        #expect(supported.namedRests == [" wants to verify."])
        #expect(unsupported.namedRests == [" wants to verify, but Fabric doesn't support its methods.", " wants to verify, but Fabric can't."])
        #expect(unsupported.namelessForms == ["Wants to verify, but Fabric can't.", "Fabric can't verify it.", "Can't verify."])
    }

    /// Device glyphs come from the words of the display name: phones and tablets take the phone, Mac laptops the
    /// laptop, anything else (unnamed included) the desktop.
    @Test func deviceGlyphFollowsTheDisplayName() {
        // Arrange
        let names: [(String?, DeviceGlyph)] = [
            ("Element on Pixel 8", .phone), ("Ava's iPad", .phone), ("Fabric on MacBook Air", .laptop), ("Work laptop", .laptop),
            ("Fabric on Studio", .desktop), (nil, .desktop),
        ]

        // Act
        let glyphs = names.map { DeviceGlyph(name: $0.0) }

        // Assert
        #expect(glyphs == names.map(\.1))
    }
}
