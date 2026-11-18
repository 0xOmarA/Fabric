import FabricAccount
import FabricRuntime
import FabricStore
import FabricSync
import Foundation
import Testing

/// Every module set this build declares creates on a fresh file, each module's statements in their written order
/// (`SchemaModuleSet.createOnAFreshFile`): the sets FabricRuntime can reach here, the UI sets in FabricAppRoleTests
/// (`UIModuleSetsCreateTests`) and the host's in FabricHostTests (`HostModuleSetCreatesTests`). A guard lists every
/// source file that builds a set, so a new set without such a check fails here.
struct EveryModuleSetCreatesTests {
    /// The sets of the files FabricRuntime owns or composes.
    private static func sets() throws -> [(String, SchemaModuleSet)] {
        [
            ("account store", try AccountComposition.accountModules()),
            ("account store, data core only", try AccountSchema.dataCoreModuleSet()),
            ("inbox", try SchemaModuleSet.inbox),
            ("search file", try SchemaModuleSet.searchFile),
            ("registry", try SchemaModuleSet.registry),
            ("registry with device preferences", try SchemaModuleSet.registryWithDevicePreference),
            ("registry with agent access", try SchemaModuleSet.registryWithAgentAccess),
            ("agent status", try SchemaModuleSet.agentStatus),
        ]
    }

    /// Each set creates every module, in registration order, at its current version. Fails if any module lists a
    /// statement before one it depends on (an index before its table), which a fresh file of that set would refuse.
    @Test func everySetCreatesItsModulesInWrittenOrder() throws {
        // Arrange
        let sets = try Self.sets()

        // Act
        let created = try sets.map { name, set in (name, set.moduleIDs, try set.createOnAFreshFile().map(\.module)) }

        // Assert
        for (name, expected, records) in created {
            #expect(Set(records) == Set(expected) && records.count == expected.count, "\(name): \(records)")
        }
    }

    /// The search side names the search file's tables without `search.` on connections that attach it to the account
    /// store (the writer's statements, 2026-11-18), and SQLite resolves an unqualified name in the store before any
    /// attached file: so no table, index, trigger or view of the account store may share a name with one of the
    /// search file, or such a statement would read or write the store. Fails when a module of either adds a name the
    /// other has.
    @Test func theAccountStoreAndTheSearchFileShareNoName() throws {
        // Arrange
        let store = try AccountComposition.accountModules()
        let search = try SchemaModuleSet.searchFile

        // Act
        let shared = try store.schemaNamesOnAFreshFile().intersection(try search.schemaNamesOnAFreshFile())
        let searchNames = try search.schemaNamesOnAFreshFile()

        // Assert
        #expect(shared.isEmpty, "\(shared.sorted())")
        #expect(searchNames.isSuperset(of: ["search_record", "search_meta", "move_conversation"]), "\(searchNames.sorted())")
    }

    /// Every non-documentation line of `Sources/` that builds a module set is in a file whose set a creation test
    /// checks, or in one of the files named as exempt with the reason. Fails when a new set appears without a check.
    @Test func everyFileThatBuildsASetIsChecked() throws {
        // Arrange
        let checked: Set<String> = [
            "Sources/FabricAccount/Registry/RegistryModule.swift",
            "Sources/FabricAppRole/State/UIStateFile.swift",
            "Sources/FabricHostKit/Environment/HostUIState.swift",
            "Sources/FabricRuntime/Account/Composition/AccountComposition.swift",
            "Sources/FabricRuntime/Agent/AgentModule.swift",
            "Sources/FabricRuntime/AgentAccess/Grants/AgentAccessModule.swift",
            "Sources/FabricRuntime/Registration/DevicePreferenceModule.swift",
            "Sources/FabricStore/Inbox/InboxModule.swift",
            "Sources/FabricStore/Schema/Modules/SearchFileModule.swift",
            "Sources/FabricSync/Schema/AccountSchema.swift",
            "Sources/FabricUI/Composer/Drafts/DraftModule.swift",
        ]
        let exemptions: [String: String] = [
            "Sources/FabricStore/Modules/SchemaCatalog.swift": "accountStore(_:) itself, which every account-store set goes through",
            "Sources/FabricTestDoubles/Base/Timeline/SyntheticTimelineSeeder.swift": "a timeline-seeding module of test stores only",
            "Sources/FabricBench/E2EE/DecryptionBenchStore.swift": "a benchmark's subset of the account store's modules, checked in full",
        ]
        let exempt = Set(exemptions.keys)
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()

        // Act
        let building = try Self.filesBuildingSets(under: root)

        // Assert
        #expect(building.subtracting(checked).subtracting(exempt).isEmpty, "unchecked: \(building.subtracting(checked).subtracting(exempt))")
        #expect(checked.subtracting(building).isEmpty, "no longer building a set: \(checked.subtracting(building))")
    }

    /// The repository-relative paths of the Swift files under `Sources/` with a non-documentation line that builds a
    /// module set.
    private static func filesBuildingSets(under root: URL) throws -> Set<String> {
        let sources = root.appending(path: "Sources")
        guard let walk = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return []
        }
        var found: Set<String> = []
        for case let file as URL in walk where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let builds = text.split(separator: "\n").contains { line in
                let trimmed = line.drop { $0 == " " }
                return !trimmed.hasPrefix("//")
                    && (trimmed.contains("SchemaModuleSet([") || trimmed.contains("SchemaModuleSet.accountStore("))
            }
            if builds {
                let relative = file.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)
                found.insert(String(relative.drop { $0 == "/" }))
            }
        }
        return found
    }
}
