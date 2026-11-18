import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import Testing

/// The pure values of the sharing-policy setting (EI 1.18, A44) and of the history-sharing fact (EI 1.30, A82): the
/// stored codes and command names of the policies, the setting's precedence with the spec's default, the
/// `setSharingPolicy` payload, and the one rule of which encrypted history may be shared with new members.
struct SharingSettingValuesTests {
    /// Each policy keeps its stored code and command name, a name reads back as its policy, and a name this build does
    /// not know is refused rather than read as some policy.
    @Test func sharingPolicyCodesAndNamesNeverChange() throws {
        // Arrange
        let policies = SharingPolicy.allCases

        // Act
        let codes = policies.map(\.rawValue)
        let names = policies.map(\.name)
        let read = try names.map { try SharingPolicy(name: $0) }
        let refused = #expect(throws: JSONDecodingError.self) { try SharingPolicy(name: "everyone") }

        // Assert
        #expect(codes == [1, 2, 3, 4])
        #expect(names == ["crossSignedOrIdentityless", "crossSignedOnly", "verifiedUsersOnly", "allDevices"])
        #expect(read == policies)
        #expect(refused != nil)
    }

    /// A room's override wins over the account's choice, the account's choice over the default, and the default of an
    /// account that never chose is the spec's: only devices their owner cross-signed (owner decision 15).
    @Test func theOverrideBeatsTheAccountChoiceWhichBeatsTheSpecDefault() {
        // Arrange
        let settings = [
            SharingPolicySettings(account: .notChosen, room: .inheritsAccount),
            SharingPolicySettings(account: .chosen(.crossSignedOrIdentityless), room: .inheritsAccount),
            SharingPolicySettings(account: .chosen(.crossSignedOrIdentityless), room: .overrides(.verifiedUsersOnly)),
            SharingPolicySettings(account: .notChosen, room: .overrides(.crossSignedOrIdentityless)),
        ]

        // Act
        let effective = settings.map(\.effective)

        // Assert
        #expect(SharingPolicy.accountDefault == .crossSignedOnly)
        #expect(effective == [.crossSignedOnly, .crossSignedOrIdentityless, .verifiedUsersOnly, .crossSignedOrIdentityless])
    }

    /// Every `setSharingPolicy` change reads back from its JSON form, a room without a policy clears the override, and
    /// an unknown scope or policy is refused.
    @Test func setSharingPolicyPayloadRoundTripsAndRefusesUnknowns() throws {
        // Arrange
        let room = try RoomId("!policy:fabric.test")
        let changes: [SharingPolicyChange] = [
            .account(.verifiedUsersOnly), .roomOverride(room, .crossSignedOrIdentityless), .clearRoomOverride(room),
        ]
        let unknown = [#"{"scope":"device","policy":"crossSignedOnly"}"#, #"{"scope":"account","policy":"everyone"}"#, #"{"scope":"account"}"#]

        // Act
        let read = try changes.map { change in
            try SharingPolicyCommand(json: try JSONDocument.parse(SharingPolicyCommand(change).jsonValue().encoded()).root).change
        }
        let cleared = try SharingPolicyCommand(json: try JSONDocument.parse(Array(#"{"scope":"room","room":"!policy:fabric.test"}"#.utf8)).root)
        let refused = unknown.map { text in
            (try? SharingPolicyCommand(json: try JSONDocument.parse(Array(text.utf8)).root)) == nil
        }

        // Assert
        #expect(read == changes)
        #expect(cleared.change == .clearRoomOverride(room))
        #expect(refused == [true, true, true])
    }

    /// The history-sharing fact over every encryption and visibility: encrypted rooms whose visibility is `shared`,
    /// `world_readable` or absent (the spec default) share with new members; `joined`, `invited` and a value Fabric does
    /// not know do not; an unencrypted room never does; and while the encryption or the visibility has not arrived the
    /// fact is unknown. The flag a session gets is `shared` exactly where the fact says shared.
    @Test func historySharingDisplayFollowsVisibilityAndEncryption() {
        // Arrange
        let visibilities: [Knowledge<HistoryVisibility>] = [
            .known(.shared), .known(.worldReadable), .confirmedAbsent, .known(.joined), .known(.invited), .known(.unknown("org.example")),
            .unknown(.notYetLoaded),
        ]
        let encryptions: [HistorySharingEncryption] = [.encrypted, .unencrypted, .unknown]

        // Act
        let table = encryptions.map { encryption in visibilities.map { HistorySharingRule.display(encryption: encryption, visibility: $0) } }
        let sessions = visibilities.map(HistorySharingRule.sessions(under:))

        // Assert
        #expect(table[0] == [.sharedWithNewMembers, .sharedWithNewMembers, .sharedWithNewMembers, .notShared, .notShared, .notShared, .unknown])
        #expect(table[1] == Array(repeating: .notShared, count: visibilities.count))
        #expect(table[2] == Array(repeating: .unknown, count: visibilities.count))
        #expect(sessions == [.shared, .shared, .shared, .notShared, .notShared, .notShared, .notShared])
    }
}
