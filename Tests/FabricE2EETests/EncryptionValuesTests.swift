import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import Testing

/// The pure values of the encryption service (EI 1.17 to 1.19): the decision table, the sharing policy table,
/// the clamped rotation limits and the stored forms a send keeps in its payload.
struct EncryptionValuesTests {
    /// Every row of EI 1.17's decision table, and a redaction and a reaction are server-readable in each room (DC 9.4's
    /// named exceptions, the reaction since the owner's report R19), and no other type is.
    @Test func decisionTableHolds() throws {
        // Arrange
        let confirmation = PlaintextConfirmation(evidence: .stateEndpoint, commit: try CommitSeq(7))
        let facts: [RoomEncryptionFact] = [
            .unknown, .unencrypted(confirmedBy: confirmation),
            .encrypted(RoomEncryptionParameters(algorithm: .megolmV1, period: .specDefault, messages: .declared(10)), downgrade: .stateMissingOrInvalid),
            .encrypted(RoomEncryptionParameters(algorithm: .unknown("org.example"), period: .specDefault, messages: .specDefault), downgrade: .none),
            .encrypted(RoomEncryptionParameters(algorithm: .olmV1, period: .specDefault, messages: .specDefault), downgrade: .none),
        ]
        let message = try EventType("m.room.message")
        let redaction = try EventType("m.room.redaction")
        let reaction = try EventType("m.reaction")

        // Act
        let decisions = facts.map { EncryptionDecision.of($0, eventType: message) }
        let redactions = facts.map { EncryptionDecision.of($0, eventType: redaction) }
        let reactions = facts.map { EncryptionDecision.of($0, eventType: reaction) }

        // Assert
        #expect(
            decisions == [
                .awaitState(.encryptionState), .plaintext(confirmedBy: confirmation),
                .encrypt(MegolmSettings(limits: RotationLimits(period: .specDefault, messages: .declared(10)), downgrade: .stateMissingOrInvalid)),
                .refuse(.unsupportedAlgorithm("org.example")), .refuse(.unsupportedAlgorithm("m.olm.v1.curve25519-aes-sha2")),
            ])
        #expect(redactions == Array(repeating: .serverReadable(redaction), count: facts.count))
        #expect(reactions == Array(repeating: .serverReadable(reaction), count: facts.count))
        #expect(EncryptionDecision.serverReadableTypes == ["m.room.redaction", "m.reaction"])
    }

    /// The policy shares with every device of a user without an identity only under the default, with a user's
    /// cross-signed devices under the first two policies, and only with verified users' cross-signed devices
    /// under the third; every other device is withheld with `m.unverified`.
    @Test func sharingPolicyTableHolds() {
        // Arrange
        let identities: [UserIdentityStanding] = [.noIdentity, .publishes(.unpinned), .publishes(.pinned), .publishes(.verified)]
        let signings: [DeviceSigning] = [.crossSigned, .notCrossSigned]
        let policies: [SharingPolicy] = [.crossSignedOrIdentityless, .crossSignedOnly, .verifiedUsersOnly]

        // Act
        let shared = policies.map { policy in
            identities.flatMap { identity in
                signings.map { signing in policy.evaluate(DeviceStanding(identity: identity, crossSigning: signing)) == .share }
            }
        }

        // Assert
        #expect(shared[0] == [true, true, true, false, true, false, true, false])
        #expect(shared[1] == [true, false, true, false, true, false, true, false])
        #expect(shared[2] == [false, false, false, false, false, false, true, false])
    }

    /// Unstated or non-positive limits are the spec defaults, stated ones are held between one hour (or one
    /// message) and the defaults.
    @Test func rotationLimitsClampDeclaredValues() {
        // Arrange
        let periods: [DeclaredRotation] = [.specDefault, .declared(-5), .declared(1_000), .declared(86_400_000), .declared(10_000_000_000)]
        let counts: [DeclaredRotation] = [.specDefault, .declared(0), .declared(1), .declared(50), .declared(1_000)]

        // Act
        let limits = zip(periods, counts).map { RotationLimits(period: $0, messages: $1) }

        // Assert
        #expect(limits.map(\.periodMilliseconds) == [604_800_000, 604_800_000, 3_600_000, 86_400_000, 604_800_000])
        #expect(limits.map(\.messageLimit) == [100, 100, 1, 50, 100])
    }

    /// Waits, outcomes, blocks, session references and completion payloads decode back to what was encoded,
    /// and a stored wait of an unknown kind is refused instead of read as another.
    @Test func storedSendStateRoundTripsThroughJSON() throws {
        // Arrange
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let waits: [ShareWait] = [
            .gateUnconfirmed, .ownMembershipPending, .membersIncomplete, .homeserverTimeUnknown, .deviceListsQuerying([bob]),
            .olmSessionsClaiming([DeviceAddress(user: bob, device: phone)]),
        ]
        let outcomes: [PolicyOutcome] = [
            .allDevices,
            .withheldFrom([WithheldDevice(user: bob, target: .device(phone), code: .unverified), WithheldDevice(user: bob, target: .allDevices, code: .noOlm)]),
        ]
        let blocks: [PolicyBlock] = [.verifiedIdentityChanged([bob]), .identityChangeUnacknowledged([bob])]
        let session = OutboundSessionRef(sessionId: try MegolmSessionId("c2Vzc2lvbg"))
        let payload = CompleteSharesPayload(room: try RoomId("!room:fabric.test"), session: session.sessionId, purpose: .verification(peer: bob))

        // Act
        let decodedWaits = try waits.map { try ShareWait(json: try Self.view($0.jsonValue())) }
        let decodedOutcomes = try outcomes.map { try PolicyOutcome(json: try Self.view($0.jsonValue())) }
        let decodedBlocks = try blocks.map { try PolicyBlock(json: try Self.view($0.jsonValue())) }
        let decodedSession = try OutboundSessionRef(json: try Self.view(session.jsonValue()))
        let decodedPayload = try CompleteSharesPayload(json: try Self.view(payload.jsonValue()))
        let unknown = Result { try ShareWait(json: try Self.view(["wait": "somethingElse"])) }

        // Assert
        #expect(decodedWaits == waits)
        #expect(decodedOutcomes == outcomes)
        #expect(decodedBlocks == blocks)
        #expect(decodedSession == session)
        #expect(decodedPayload.room == payload.room && decodedPayload.session == payload.session && decodedPayload.purpose == payload.purpose)
        #expect((try? unknown.get()) == nil)
    }

    /// The view of an encoded value.
    private static func view(_ value: JSONValue) throws -> JSONView {
        try JSONDocument.parse(value.encoded()).root
    }
}
