internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// The control line of the storage settings (DC 16; PN 4.3): `storageSettings` changes the stored settings through the
/// inbox. There is no `evict` line any more: Fabric never removes a message because the store grew (owner 2026-11-23).
///
/// ```
/// {"cmd": "storageSettings", "args": {"account": "…", "budgetBytes": 1000000, "keepAllEncryptedHistory": false}}
/// ```
extension HostController {
    /// The user changes the account's storage settings (DC 16): `sync.setStorageSettings` in the inbox with the budget
    /// and "Keep all encrypted history on this Mac", as the Storage pane submits them; the owner imports it and the
    /// next compaction trigger reads the new budget. Answers the command's ID.
    ///
    /// ```
    /// {"cmd": "storageSettings", "args": {"account": "…", "budgetBytes": 1000000, "keepAllEncryptedHistory": false}}
    /// ```
    func storageSettings(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "storageSettings")
        let budget: StoreBytes
        do {
            budget = try StoreBytes(try arguments.required(Int64.self, "budgetBytes", of: "storageSettings"))
        } catch {
            throw .badRequest("storageSettings budgetBytes is not negative")
        }
        let keepAll = try arguments.required(Bool.self, "keepAllEncryptedHistory", of: "storageSettings")
        let settings = StorageSettings(budget: budget, encryptedHistory: keepAll ? .keptAll : .evictable)
        let command: Command
        do {
            command = try Command(SetStorageSettingsCommand(settings: settings), lane: .independent, origin: .ui)
        } catch {
            throw .hostFailure("the storage settings command's version range is empty")
        }
        let receipt = try await submitToInbox(command, of: account)
        return ["command": .string(String(describing: receipt.id))]
    }

}

