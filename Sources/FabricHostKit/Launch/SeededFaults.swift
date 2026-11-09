internal import FabricAgentAccess
internal import FabricAgentAccessFixtures
internal import FabricRuntime

/// `--seeded-fault <name>` (agent access 17.5): one mistake a generic test claims to catch, switched on in a test host,
/// so the test is shown failing on it (W12.7i's AA-G4 and AA-G5; W12.7s to W12.7y add their cases here and never edit
/// `HostOptions.swift`). Every host a scenario launches gets the same option, and each fault acts only where its
/// mistake would live: an agent host's served catalog, or an app host's writer. No shipping executable parses it.
enum SeededFault: String, Sendable, CaseIterable {
    /// AA-G4 `annotationsTellTheTruth`: an agent host serving the fixtures serves `fixture_step` declared as reaching a
    /// state, so its listed hints call it idempotent while each call asks in Fabric and adds a message
    /// (`FixtureFault.wrongAnnotation`).
    case wrongAnnotation = "wrong-annotation"
    /// AA-G5 `scopeIsEnforcedInEveryLayer`: an app host's `approveAgentClient` writes every grant at Read and Send, with
    /// the classes Read and Send admits, whatever scope the line names, so a client the user approved Read Only lists
    /// and runs the send tools.
    case unenforcedScope = "unenforced-scope"

    /// The fault `text` names; any other name is refused with the option's name.
    init(parsing text: String) throws(HostOptionError) {
        guard let fault = SeededFault(rawValue: text) else {
            throw .malformed("--seeded-fault", text)
        }
        self = fault
    }

    /// The catalog entries an agent host serves under `fault`: `entries` with the fault's fixture twin in place.
    static func served(_ entries: [AccessCatalogEntry], under fault: SeededFault?) -> [AccessCatalogEntry] {
        switch fault {
        case .wrongAnnotation: FixtureCatalog.seeding(.wrongAnnotation, into: entries)
        case .unenforcedScope, nil: entries
        }
    }

    /// The scope an app host's writer records when the user chose `scope`, under `fault`.
    static func written(_ scope: AccessScope, under fault: SeededFault?) -> AccessScope {
        switch fault {
        case .unenforcedScope: .readAndSend
        case .wrongAnnotation, nil: scope
        }
    }
}
