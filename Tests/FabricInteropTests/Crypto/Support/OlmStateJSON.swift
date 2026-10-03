import FabricCore
import FabricCrypto
import FabricJSON

/// Fabric's Olm session state in the vodozemac oracle's state format (`session_from_state`,
/// `session_state`), so a twin can be built from Fabric's state and vodozemac's state compared with it
/// field by field.
enum OlmStateJSON {
    /// The oracle form of `state`; secrets travel as Base64 because the oracle is a test counterpart.
    static func value(of state: OlmSessionState) -> JSONValue {
        let sending: JSONValue =
            switch state.ratchet.sending {
            case .active(let active):
                [
                    "type": "active", "root_key": .string(Base64.encode(active.rootKey.revealed)),
                    "ratchet_secret": .string(Base64.encode(active.ratchetKey.secret.revealed)),
                    "chain_key": .string(Base64.encode(active.chain.key.revealed)), "chain_index": number(active.chain.index),
                ]
            case .inactive(let inactive):
                [
                    "type": "inactive", "root_key": .string(Base64.encode(inactive.rootKey.revealed)),
                    "remote_ratchet_key": .string(inactive.remoteRatchetKey.base64),
                ]
            }
        let receiving: [JSONValue] = state.ratchet.receivingChains.map { chain in
            [
                "ratchet_key": .string(chain.ratchetKey.base64), "chain_key": .string(Base64.encode(chain.chain.key.revealed)),
                "chain_index": number(chain.chain.index),
                "skipped": .array(
                    chain.skippedKeys.map { skipped in
                        ["index": number(skipped.index), "key": .string(Base64.encode(skipped.key.revealed))]
                    }),
            ]
        }
        return [
            "identity_key": .string(state.keys.identityKey.base64), "base_key": .string(state.keys.baseKey.base64),
            "one_time_key": .string(state.keys.oneTimeKey.base64), "sending": sending, "receiving": .array(receiving),
        ]
    }

    /// A chain index as a JSON integer.
    private static func number(_ value: UInt64) -> JSONValue {
        .number(JSONNumber(Int64(truncatingIfNeeded: value)))
    }
}
