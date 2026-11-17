import FabricE2EE
import FabricUI
import Testing

/// Settings › Privacy & Security's "Send message keys to" (3.24.6): the pop-up turns the item a person picks into the
/// policy written through the item's own pair, so the words and the policy cannot part, whatever the order.
struct SendKeysChoicesTests {
    /// Each item's words name its policy, every policy is offered once, and the most open choice comes first.
    @Test func eachItemsWordsNameItsPolicy() {
        // Arrange
        let expected: [String: SharingPolicy] = [
            "Everyone in the Conversation, on All Their Devices": .allDevices, "Devices Their Owners Verified": .crossSignedOnly,
            "Also People Who Don't Verify": .crossSignedOrIdentityless, "Only People I've Verified": .verifiedUsersOnly,
        ]

        // Act
        let offered = PrivacyCopy.sharingPolicies

        // Assert
        #expect(Dictionary(uniqueKeysWithValues: offered.map { ($0.title, $0.policy) }) == expected)
        #expect(Set(offered.map(\.policy)) == Set(SharingPolicy.allCases))
        #expect(offered.count == SharingPolicy.allCases.count)
        #expect(offered.first?.policy == .allDevices)
    }
}
