import Testing

import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness

/// Differential tests of `RoomVersionRules.redact` against tuwunel (DC 20.2, third-party oracle).
struct RedactionInteropTests {
    /// For every room version, Fabric's redacted form of an event equals the redacted event tuwunel serves,
    /// byte for byte in canonical JSON (DC 20.2).
    ///
    /// A nio user creates one room of each version tuwunel can create (3 to 12) and sends events that touch
    /// every rule of the five algorithms: messages, custom state, `m.room.member` with `third_party_invite`,
    /// a second user's join through a `restricted` join rule (versions 8 to 12, where tuwunel writes
    /// `join_authorised_via_users_server`), `m.room.join_rules` with `allow`,
    /// `m.room.aliases`, `m.room.history_visibility`, `m.room.power_levels` with `invite` and
    /// `notifications` and an `m.room.redaction` (tuwunel refuses to redact `m.room.create`, whose rule is
    /// covered by the unit tests against the spec text). Each original is read from tuwunel, then
    /// nio redacts it and tuwunel's redacted form is read again. Versions 1 and 2, which tuwunel refuses to
    /// create, share `v1-redactions` with version 3, so their rules are compared against the version 3 room.
    /// The served `unsigned` (which carries `redacted_because`) is excluded, as is the top-level `redacts`
    /// copy servers add to version 11+ redaction events; that copy is asserted to equal `content.redacts`.
    @Test func redactionMatchesTuwunelForEveryRoomVersion() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "redaction")) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "alice")
            let nio = try await NioPeer.start(account: account, homeserver: instance.baseURL)
            try await nio.syncOnce()
            let scenario = try await RedactionScenario.start(instance: instance, account: account, nio: nio)
            var subjects: [KnownRoomVersion: [RedactionSubject]] = [:]
            for version in RedactionScenario.creatableVersions {
                subjects[version] = try await scenario.prepareSubjects(version: version)
            }

            // Act
            var comparisons: [RedactionComparison] = []
            var served: [JSONDocument] = []
            for version in RedactionScenario.creatableVersions {
                for subject in subjects[version] ?? [] {
                    _ = try await scenario.redact(subject.event, in: subject.room)
                    let redacted = try await scenario.event(subject.event, in: subject.room)
                    served.append(redacted)
                    for rules in RedactionScenario.rulesChecked(in: version) {
                        comparisons.append(try RedactionComparison.compare(subject, served: redacted, rules: rules))
                    }
                }
            }
            await nio.stop()

            // Assert
            #expect(comparisons.count == 10 * 12 + 5)
            #expect(served.allSatisfy { $0.carriesRedactedBecause })
            #expect(served.filter { $0.topLevelRedacts != nil }.allSatisfy { $0.topLevelRedacts == $0.contentRedacts })
            for comparison in comparisons {
                #expect(comparison.fabric == comparison.tuwunel, "\(comparison.label)")
            }
        }
    }
}
