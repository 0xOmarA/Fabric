import FabricAccount
import FabricCore
import FabricUI
import Testing

@testable import FabricAppRole
@testable import FabricRuntime

/// Settings › Agents' apps card (DESIGN.md 3.24.13, agent access 4.3): damaged requests come before the decided apps,
/// which are listed by name, and each decided app's line says only what its verified grants allow.
struct AgentAppsReaderTests {
    /// An account of the tests.
    static let ava = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")

    /// A client named `name`.
    static func client(_ name: String, _ decision: ClientDecision) -> AccessClientRecord {
        AccessClientRecord(
            identity: ClientIdentity(
                code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("org.example." + name.lowercased())), kind: .commandLineAgent,
                displayName: name, iconPath: nil),
            decision: decision, generation: 1)
    }

    /// A verified grant of `client` on Ava's account with `scope`.
    static func grant(_ client: AccessClientRecord, _ scope: AccessScope) -> VerifiedGrant {
        VerifiedGrant(
            client: client.identity.key, account: ava, generation: 1,
            body: GrantBody(scope: scope, options: .defaults, consentedClasses: [], grantedAt: nil))
    }

    /// The decided apps after the damaged request, by name: a refusal is "Not allowed", an approval with a send grant
    /// "Can read and send", one with only a read grant "Can read", one whose grant row did not open "Approval damaged",
    /// and one that holds no grant at all "No access", never "Can read".
    @Test func decidedAppsSayWhatTheirGrantsAllow() {
        // Arrange
        let zed = Self.client("Zed", .approved)
        let ada = Self.client("Ada", .denied)
        let bob = Self.client("Bob", .approved)
        let cy = Self.client("Cy", .approved)
        let reader = Self.client("Reader", .approved)
        let damagedRequest = Self.client("Unknown", .approved).identity.key
        let set = VerifiedGrantSet(
            generation: 1, clients: [:], grants: [zed.identity.key: [Self.grant(zed, .readAndSend)], reader.identity.key: [Self.grant(reader, .read)]],
            damaged: [DamagedGrant(client: cy.identity.key, account: Self.ava)], keyUnavailable: [])

        // Act
        let rows = AgentAppsReader.rows([.damaged(damagedRequest)], clients: [zed, ada, bob, cy, reader], grants: .verified(set))

        // Assert
        #expect(rows.map(\.name) == [AgentsCopy.damagedRequest, "Ada", "Bob", "Cy", "Reader", "Zed"])
        #expect(
            rows.map(\.status) == [
                AgentsCopy.damagedRequestStatus, AgentsCopy.notAllowed, AgentsCopy.noAccess, AgentsCopy.approvalDamaged, AgentsCopy.canRead,
                AgentsCopy.canReadAndSend,
            ])
        #expect(rows.allSatisfy { $0.request == nil })
    }

    /// An approved app holds no grant in effect while agent access is off, and its grants cannot be checked while an
    /// account's key cannot be read; approvals that do not match their anchor read as damaged.
    @Test func approvedAppWithoutAGrantInEffectNeverReadsAsAllowed() {
        // Arrange
        let app = Self.client("Claude Code", .approved)
        let locked = VerifiedGrantSet(generation: 1, clients: [:], grants: [:], damaged: [], keyUnavailable: [Self.ava])

        // Act
        let whileLocked = AgentAppsReader.status(of: app, grants: .verified(locked))
        let whileOff = AgentAppsReader.status(of: app, grants: .accessOff)
        let unanchored = AgentAppsReader.status(of: app, grants: .anchorUnverified(.missing))

        // Assert
        #expect(whileLocked == AgentsCopy.cantCheck)
        #expect(whileOff == AgentsCopy.noAccess)
        #expect(unanchored == AgentsCopy.approvalDamaged)
    }
}
