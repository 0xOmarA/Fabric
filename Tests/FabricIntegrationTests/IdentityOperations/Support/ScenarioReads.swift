import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricTestHarness
import Foundation

/// Reads of the server and of Fabric's requests that the identity tests assert on.
extension IdentityScenario {
    /// The account-data writes Fabric sent after the first `since` requests whose target contains `fragment`.
    func fabricWrites(to fragment: String, since mark: Int = 0) -> [SentRequest] {
        device.sender.requests.dropFirst(mark).filter { $0.operation == .setAccountData && $0.target.contains(fragment) }
    }

    /// The key ID of the last key description Fabric wrote (an operation's new key N).
    func fabricDescribedKeyId() -> String? {
        guard let target = fabricWrites(to: "m.secret_storage.key.").last?.target,
            let range = target.range(of: "m.secret_storage.key.", options: .backwards)
        else {
            return nil
        }
        return String(target[range.upperBound...]).components(separatedBy: CharacterSet(charactersIn: "?/")).first
    }

    /// The `encrypted` entries of the three cross-signing secrets as the server holds them: secret, key ID, member.
    func crossSigningDocuments() async throws -> SecretDocuments {
        var documents: SecretDocuments = [:]
        for secret in SecretName.crossSigning {
            guard let content = try await accountData(secret.wireValue), case .some(.object(let map)) = content["encrypted"] else {
                documents[secret.wireValue] = [:]
                continue
            }
            var entries: [String: [String: String]] = [:]
            for member in map.members {
                guard case .object(let entry) = member.value else {
                    continue
                }
                var fields: [String: String] = [:]
                for field in entry.members {
                    if case .string(let text) = field.value {
                        fields[field.key.rawValue] = text
                    }
                }
                entries[member.key.rawValue] = fields
            }
            documents[secret.wireValue] = entries
        }
        return documents
    }
}

/// Secret documents' entries: secret name → key ID → member → value.
typealias SecretDocuments = [String: [String: [String: String]]]
