/// Why a registry could not be turned into the registry of another release (`IntentKindRegistry.redeclaring`,
/// `CommandHandlerRegistry.aliasing`; CR-W10-3-1): a Fabric bug in the composition that asked for it.
package enum RegistryVariantError: Error, Sendable, Equatable {
    /// The intent kind to redeclare is not registered.
    case intentKindNotRegistered(IntentKindID)
    /// The redeclared payload versions are not valid.
    case invalidPayloadVersions(IntentKindID, PayloadVersionRangeError)
    /// The command kind to alias has no handler.
    case commandKindNotRegistered(CommandKindID)
    /// The alias is already a registered command kind.
    case commandKindTaken(CommandKindID)
}
