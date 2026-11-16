import FabricMCPRelay
import Testing

extension FabricMCPRelaySuite {
    /// The requirement each side of the program connection places on the other (`SigningRequirement`, agent access
    /// 3.2, 3.4): its own team when signed with one, the identifier alone for an ad-hoc build, and none any code meets
    /// when the own signature could not be read, never the ad-hoc requirement.
    @Suite struct SigningRequirementTests {
        /// The three readings of the own signature give the three requirements.
        @Test func anUnreadableOwnSignatureRequiresWhatNoCodeMeets() {
            // Arrange
            let identifier = "app.fabric.mac.tests"

            // Act
            let signed = SigningRequirement.text(identifier: identifier, ownTeam: .team("FABRIC0001"))
            let adHoc = SigningRequirement.text(identifier: identifier, ownTeam: .noTeam)
            let unreadable = SigningRequirement.text(identifier: identifier, ownTeam: .unreadable)

            // Assert
            #expect(signed == #"identifier "app.fabric.mac.tests" and anchor apple generic and certificate leaf[subject.OU] = "FABRIC0001""#)
            #expect(adHoc == #"identifier "app.fabric.mac.tests""#)
            #expect(unreadable == "never")
        }
    }
}
