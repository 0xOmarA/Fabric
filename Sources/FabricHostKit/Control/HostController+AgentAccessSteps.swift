internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore
internal import FabricWork

/// The `accessSteps` probe (agent access 17.3, 4.7, W12.7f's part): what each open Fabric-side step of an account asks,
/// as its sheet draws it. The step sheet itself is the app's (W14.9); a scenario that checks "the sheet shows the value's
/// line" reads the same parts here: the step's template, slots and rows, and the prepared command's preview through its
/// kind's registration, with the Fabric line of a value whose class needs the step. Only a host that serves agent
/// access answers it, since the kinds the preview is read with are the server's.
///
/// ```
/// → {"cmd": "probe", "args": {"probe": "accessSteps", "account": "…"}}
/// ← {"steps": [{"step": "…", "kind": "fixture_moderate", "state": "pending", "expiresAt": 1730000000000, "body": {…},
///               "prepared": {"kind": "sync.membership", "rows": [{"label": "Change", "value": "Ban"}], "stepLine": "This bans someone from a conversation."}}]}
/// ```
extension HostController {
    /// Every open step of `account`, oldest first, each with its expiry in milliseconds on the account's homeserver clock
    /// (4.7), its opened body (`null` when it does not open with its row's binding) and, for a body that submits a command,
    /// that command's preview.
    func accessSteps(of account: AccountKey) async throws(ControlFailure) -> JSONValue {
        guard let kinds = serving.kinds else {
            throw .hostFailure("agent access is not serving in this host")
        }
        let rows: [AccessStepRow]
        do throws(StoreFailure) {
            rows = try await environment.agentStore.openAccessSteps().filter { $0.account == account }
        } catch {
            throw .hostFailure("the steps could not be read: \(error)")
        }
        let keys: AccountAccessKeys
        do throws(ToolError) {
            keys = try await ProcessAccessKeys(access: access).keys(for: account)
        } catch {
            throw .hostFailure("the account's access keys could not be read: \(error.code)")
        }
        return ["steps": .array(rows.map { Self.sheet(of: $0, keys: keys, kinds: kinds) })]
    }

    /// One step as its sheet draws it.
    private static func sheet(of row: AccessStepRow, keys: AccountAccessKeys, kinds: RegisteredKinds) -> JSONValue {
        var object: JSONObject = [
            "step": .string(row.id.hex), "kind": .string(row.kind.rawValue), "state": .string(String(describing: row.state)),
            "expiresAt": .number(JSONNumber(row.expiresAt.milliseconds)),
        ]
        guard let body = StepBodies.open(row, keys: keys) else {
            object["body"] = .null
            return .object(object)
        }
        object["body"] = body.step.jsonValue()
        switch body.action {
        case .submit(let submission):
            object["prepared"] = Self.prepared(submission.command, kinds: kinds)
        case .readFile:
            object["prepared"] = .null
        }
        return .object(object)
    }

    /// The prepared command's kind and preview: its labelled rows and Fabric's line (`null` for a value whose class
    /// needs no step), or `"unavailable"` when its kind does not read the payload.
    private static func prepared(_ command: StepCommand, kinds: RegisteredKinds) -> JSONValue {
        guard let document = try? JSONDocument.parse(command.payload.encoded()) else {
            return ["kind": .string(command.kind.rawValue), "preview": "unavailable"]
        }
        switch kinds.preview(ofPrepared: command.kind, payload: document.root) {
        case .unavailable:
            return ["kind": .string(command.kind.rawValue), "preview": "unavailable"]
        case .preview(let preview):
            let line: JSONValue =
                switch preview.stepLine {
                case .none: .null
                case .line(let text): .string(text)
                }
            return [
                "kind": .string(command.kind.rawValue), "rows": .array(preview.rows.map { ["label": .string($0.label), "value": Self.value($0.value)] }),
                "stepLine": line,
            ]
        }
    }

    /// A preview row's value as text: the identifier, the Fabric constant, or `message` for the command's own content.
    private static func value(_ value: PreviewValue) -> JSONValue {
        switch value {
        case .conversation(let room): .string(room.rawValue)
        case .person(let user): .string(user.rawValue)
        case .fabric(let text): .string(text)
        case .messageContent: "message"
        }
    }
}
