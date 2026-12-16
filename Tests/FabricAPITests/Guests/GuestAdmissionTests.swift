import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Foundation
import Testing

/// `guest_access.md`'s list as FabricAPI holds it (EI 1.36, ES 1.2.7).
@Suite(.serialized)
struct GuestAdmissionTests {
    /// The table equals the module: every link of the module's "Client behaviour" section, resolved to its operation
    /// through the OpenAPI files of the spec copy (the oracle, `Tests/Peers/proxy/guest_rules.py`, reads the module and
    /// never Fabric's table), with the version of its `added-in` marker and the restriction its text states (the
    /// `displayname` field of the profile operations, the peeking `/events` with `room_id`). An operation added or
    /// dropped, a loosened restriction, or a version that differs from its marker fails it.
    @Test func guestAdmissionListIsTheModulesList() throws {
        // Arrange
        let script = try Self.loaderScript()

        // Act
        let output = try SpecFixtures.runPython(script, arguments: [try SpecFixtures.specDirectory().appending(path: "data").path(percentEncoded: false)])
        let module = try JSONDocument.parse([UInt8](output.standardOutput)).root.elements().map { entry in
            ModuleEntry(
                operation: try entry.decode(String.self, at: "operation"),
                since: try entry.decodeOptional(String.self, at: "since"),
                field: try entry.member("restriction").decodeOptional(String.self, at: "keyName"),
                needsRoom: try entry.member("restriction").decode(Bool.self, at: "needsRoom"))
        }
        let table = GuestListedOperation.allCases.map { entry in
            ModuleEntry(
                operation: entry.operation.rawValue, since: Self.since(entry), field: entry.profileField,
                needsRoom: entry == .peekEvents)
        }

        // Assert
        #expect(output.status == 0, "\(output.standardError)")
        #expect(module.count == 26)
        #expect(Set(table) == Set(module), "table only: \(Set(table).subtracting(module)); module only: \(Set(module).subtracting(table))")
        #expect(GuestListedOperation.allCases.count == 26)
    }

    /// Every operation of the generated catalog, as a guest token's request: an entry of the list is `listed` (with the
    /// profile operations only for `displayname`), an operation that needs no token, or an optional-token read, is
    /// `anonymous`, and every other one is `refused`, including the optional-token writes `changePassword` and
    /// `deactivateAccount`; the peeking `/events` is listed and the deprecated `getEvents` on the same path is not.
    @Test func everyOperationHasTheAdmissionItsAuthAndTheListGive() {
        // Arrange
        let listed = Set(GuestListedOperation.allCases.map(\.operation))

        // Act
        let admissions = EndpointCatalog.specEndpoints.map { type in
            (type.operation, type.auth, type.effect, GuestAdmission.of(operation: type.operation, auth: type.auth, effect: type.effect, profileField: nil))
        }
        let displayName = GuestAdmission.of(operation: .setProfileField, auth: .accessToken, effect: .idempotentWrite, profileField: "displayname")
        let avatar = GuestAdmission.of(operation: .setProfileField, auth: .accessToken, effect: .idempotentWrite, profileField: "avatar_url")
        let timeZone = GuestAdmission.of(operation: .deleteProfileField, auth: .accessToken, effect: .idempotentWrite, profileField: "m.tz")

        // Assert
        for (operation, auth, effect, admission) in admissions where operation != .setProfileField && operation != .deleteProfileField {
            let expected: GuestAdmission =
                if listed.contains(operation) { .listed }
                else if auth == .none || (auth == .optionalToken && effect == .read) { .anonymous }
                else { .refused }
            #expect(admission == expected, "\(operation)")
        }
        #expect(displayName == .listed)
        #expect(avatar == .refused)
        #expect(timeZone == .refused)
        #expect(GuestAdmission.of(operation: .getEvents, auth: .accessToken, effect: .read, profileField: nil) == .refused)
        #expect(GuestAdmission.of(operation: .changePassword, auth: .optionalToken, effect: .nonIdempotentWrite, profileField: nil) == .refused)
    }

    /// `isListed(_:on:)` follows the newest version the server advertises: removing the display name needs v1.16, the
    /// authenticated media reads v1.12, and entries without a marker are listed on every version.
    @Test func listedEntriesFollowTheAdvertisedVersion() {
        // Arrange
        let v115 = SupportedVersions(versions: ["v1.1", "v1.11", "v1.15"])
        let v116 = SupportedVersions(versions: ["v1.16"])
        let v111 = SupportedVersions(versions: ["r0.6.1", "v1.11"])

        // Act
        let deleteOn115 = GuestAdmission.isListed(.deleteDisplayName, on: v115)
        let deleteOn116 = GuestAdmission.isListed(.deleteDisplayName, on: v116)
        let mediaOn111 = GuestAdmission.isListed(.getContentAuthed, on: v111)
        let mediaOn115 = GuestAdmission.isListed(.getContentAuthed, on: v115)
        let syncOn111 = GuestAdmission.isListed(.sync, on: v111)

        // Assert
        #expect(!deleteOn115)
        #expect(deleteOn116)
        #expect(!mediaOn111)
        #expect(mediaOn115)
        #expect(syncOn111)
    }

    /// The version of an entry as the module's marker spells it.
    private static func since(_ entry: GuestListedOperation) -> String? {
        switch entry.since {
        case .always: nil
        case .version(let version): "\(version.major).\(version.minor)"
        }
    }

    /// A script that prints the module's list as the proxy's loader reads it.
    private static func loaderScript() throws -> String {
        let proxy = SpecFixtures.repositoryRoot.appending(path: "Tests/Peers/proxy").path(percentEncoded: false)
        return """
            import json, sys
            sys.path.insert(0, \(String(reflecting: proxy)))
            import guest_rules
            entries = guest_rules.load_guest_list(sys.argv[1])
            json.dump([
                {"operation": e.operation_id, "since": e.since,
                 "restriction": {"keyName": (e.restriction.get("path") or {}).get("keyName"),
                                 "needsRoom": "room_id" in e.restriction.get("query", [])}}
                for e in entries], sys.stdout)
            """
    }
}

/// One entry as the module and as the table state it.
private struct ModuleEntry: Hashable, CustomStringConvertible {
    /// The operation ID.
    let operation: String
    /// The `added-in` version, `nil` for none.
    let since: String?
    /// The profile field the entry is limited to.
    let field: String?
    /// Whether the entry needs `room_id` (the peeking `/events`).
    let needsRoom: Bool

    /// For failure messages.
    var description: String { "\(operation)@\(since ?? "-")[\(field ?? "")\(needsRoom ? ",room_id" : "")]" }
}
