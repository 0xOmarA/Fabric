import FabricCore
import FabricPlatform
import Testing

/// The log lines that name a device left without keys survive Export Logs' secret scan (the owner's report 9, the lead's
/// item 4 of 2026-11-23): a device ID is written whole when short, and a long one (a dehydrated device is named by the
/// base64 of its key, 43 mixed-case characters, which the scan would take for a token) by its ends, so the person's own
/// export still tells which device of whom got no keys and why.
struct LoggedDeviceInExportTests {
    /// A server's ten-capital ID and a dehydrated device's base64 ID, each in the line Fabric writes for a device whose own
    /// signature fails: after the scan the short ID is whole, the long one shows its first 12 and last 4 characters, and
    /// the user, the reason and no `<redacted` survive.
    @Test func aRefusedDevicesLineKeepsItsDeviceUserAndReasonThroughTheScan() {
        // Arrange
        let short = "JLAFKJWSCS"
        let long = "Xk3qTz9w0bLr8nE2c1Hk7vY4oPaMZ6d3sQjWfUgAbCd"
        let line = { (device: String) in
            "device \(LoggedIdentifier.device(device)) of @bob:example.org gets no room keys: its keys don't check out (its own signature over its keys does not verify; check invalidSignature)"
        }

        // Act
        let shortLine = LogExportSecretScanner.redact(line(short))
        let longLine = LogExportSecretScanner.redact(line(long))
        let unshortened = LogExportSecretScanner.redact("device \(long) of @bob:example.org")

        // Assert
        #expect(shortLine == line(short))
        #expect(shortLine.contains("device JLAFKJWSCS of @bob:example.org"))
        #expect(longLine == line(long))
        #expect(longLine.contains("device Xk3qTz9w0bLr…AbCd of @bob:example.org"))
        #expect(!longLine.contains("<redacted"))
        #expect(longLine.contains("its own signature over its keys does not verify"))
        #expect(unshortened.contains("<redacted"), "the whole long ID would have been lost to the scan")
    }
}
