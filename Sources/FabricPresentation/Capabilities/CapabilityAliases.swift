// Re-exported because the build enables `MemberImportVisibility`: a file reaching `AccountCapabilities`' members or
// `AccountAction`'s cases through the aliases below must see their defining module, and every importer of
// FabricPresentation (its own files, FabricUI's and FabricAppRole's, wave-14 files among them) then does without
// editing its imports (agent access 6.5, CR-W12-53).
@_exported public import FabricAccount

/// An account's capabilities, which moved to FabricAccount so the agent's tools gate on the same value below G3 (agent
/// access 6.5, CR-W12-53). The alias keeps every file that names it through `import FabricPresentation` compiling
/// unchanged, wave-14 files among them.
package typealias AccountCapabilities = FabricAccount.AccountCapabilities

/// Every action a view model offers; moved with `AccountCapabilities` (agent access 6.5), aliased for the same reason.
package typealias AccountAction = FabricAccount.AccountAction

/// Whether an action is offered account-wide; moved with `AccountCapabilities` (agent access 6.5), aliased for the
/// same reason.
package typealias ActionAvailability = FabricAccount.ActionAvailability
