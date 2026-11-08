import FabricE2EE
@testable import FabricHostKit
import Testing

/// The sharing policy the test host's `provision` line gives an account (EI 1.18; PN's control lines; owner decision
/// 15): a test of the spec's default names `default`, a test names any policy by its command name, and a line without
/// the member chooses `crossSignedOrIdentityless` for the system suites' nio peers, which never cross-sign.
struct ProvisionedSharingPolicyTests {
    /// Every member value maps to the policy it names, no member to `crossSignedOrIdentityless`, and an unknown name is
    /// a bad request rather than some policy.
    @Test func provisionLineNamesTheAccountsSharingPolicy() {
        // Arrange
        let members: [String?] = [nil, "default", "crossSignedOnly", "crossSignedOrIdentityless", "verifiedUsersOnly"]

        // Act
        let read = members.map { try? ProvisionedSharingPolicy(member: $0) }
        let refused = #expect(throws: ControlFailure.self) { try ProvisionedSharingPolicy(member: "everyone") }

        // Assert
        #expect(
            read == [
                .chosen(.crossSignedOrIdentityless), .accountDefault, .chosen(.crossSignedOnly), .chosen(.crossSignedOrIdentityless),
                .chosen(.verifiedUsersOnly),
            ])
        #expect(refused?.kind == "bad_request")
    }
}
