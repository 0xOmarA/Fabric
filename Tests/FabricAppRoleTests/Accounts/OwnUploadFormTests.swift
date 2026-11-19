import FabricAppRole
import FabricMedia
import FabricSync
import Testing

/// What the media repository is told about one of this device's uploads follows what its hold recorded (C-13): only a
/// file recorded as sent in clear may be imported for a plain reference.
struct OwnUploadFormTests {
    /// Each recorded mode maps to what the server received; a hold with no mode, or an undecided one, says nothing.
    @Test(arguments: [
        (UploadMode?.some(.plaintext), OwnUploadForm.plaintext), (.some(.ciphertext), .ciphertext), (.some(.undecided), .unrecorded),
        (.none, .unrecorded),
    ])
    func theRecordedModeSaysWhatTheServerHolds(_ recorded: UploadMode?, _ expected: OwnUploadForm) {
        // Arrange
        let mode = recorded

        // Act
        let form = OwnUploadForm(recorded: mode)

        // Assert
        #expect(form == expected)
    }
}
