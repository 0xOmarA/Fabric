import Testing

@testable import FabricUI

/// The verification sheet's waiting lines (DESIGN 3.14.9) name the other side as a sentence does.
struct VerificationWaitingWordsTests {
    /// An own device without a name reads "your other device" in the middle of the line, never "Your other device"; a
    /// named device keeps its name.
    @Test func anUnnamedOwnDeviceIsLowerCaseInTheWaitingLine() {
        // Arrange
        let unnamed = VerificationSubject(peer: .ownDevice(nil))
        let named = VerificationSubject(peer: .ownDevice(nil), name: "Work Phone")

        // Act
        let accept = VerificationCopy.text(of: .waitingForPeer, subject: unnamed)
        let confirm = VerificationCopy.text(of: .waitingForPeerToConfirm, subject: unnamed)
        let namedAccept = VerificationCopy.text(of: .waitingForPeer, subject: named)

        // Assert
        #expect(accept == "Waiting for your other device to accept…")
        #expect(confirm == "Waiting for your other device to confirm…")
        #expect(namedAccept == "Waiting for Work Phone to accept…")
        #expect(unnamed.displayName == "Your other device")
    }
}
