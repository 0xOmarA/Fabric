package import FabricCore
package import FabricTestDoubles

/// Every scenario `FabricBench` can run, one catalog per owner folder.
///
/// An owner adds a folder under `Sources/FabricBench/` with its scenarios and one line here that includes its
/// catalog, so owners never edit each other's files. `scripts/bench.sh` lists the names through this type and
/// runs each by name, so a scenario that is not here is not in the release report.
package enum BenchCatalog {
    /// Every scenario, in catalog order.
    package static func scenarios() throws(BenchCatalogError) -> [any BenchScenario] {
        try FrameworkScenarios.all() + RichTextScenarios.all() + NetScenarios.all() + UnreadScenarios.all()
        + TextLayoutScenarios.all() + MediaScenarios.all() + SendPreparationScenarios.all() + E2EEScenarios.all() + FenceScenarios.all()
    }

    /// The scenario called `name`.
    package static func scenario(named name: ScenarioName) throws(BenchCatalogError) -> any BenchScenario {
        guard let found = try scenarios().first(where: { $0.name == name }) else {
            throw .unknownScenario(name)
        }
        return found
    }
}

/// Why a catalog could not be built or a scenario could not be looked up.
package enum BenchCatalogError: Error, Sendable, Equatable {
    /// A scenario declares a malformed name, which is a bug in its catalog.
    case invalidName(ScenarioNameError)
    /// A scenario declares a budget that cannot be met, which is a bug in its catalog.
    case invalidBudget(BudgetError)
    /// A scenario's fixed timeline specification was refused.
    case invalidTimeline(SyntheticTimelineError)
    /// A scenario's fixed sync specification was refused.
    case invalidSyncSpecification(SyntheticSyncError)
    /// A scenario's fixed account key was refused.
    case invalidAccount(IdentifierError)
    /// No catalog declares a scenario with this name.
    case unknownScenario(ScenarioName)
}
