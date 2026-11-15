package import FabricCore
package import FabricJSON
package import FabricStore

/// What the app's ask card shows of one Fabric-side step (agent access 4.7): the measured name of the app that asks,
/// the step's sentence and labelled rows, and the prepared command's preview with its Fabric line, so the person sees
/// what would happen (the message, the new name) before allowing it. The agent writes it with the step, sealed under the
/// account's sealing key for the step's own id (`SealedColumn.stepDisplay`), because the step's body is sealed under a
/// key only the agent derives; the app opens it with the keyring it already reads the activity log with. Nothing here
/// grants anything: Allow is recorded as a step answer with its MAC, and the agent runs its allow check on the body.
package struct StepDisplay: Sendable, Hashable, JSONCodable {
    /// The app's measured display name when it asked.
    package let clientName: String
    /// The step's sentence, slots and rows.
    package let step: FabricStep
    /// The prepared command's preview rows; empty when the step hides the command.
    package let preview: [StepDisplayRow]
    /// Fabric's line for a value whose class needs a step.
    package let stepLine: String?

    /// A display from its parts.
    package init(clientName: String, step: FabricStep, preview: [StepDisplayRow], stepLine: String?) {
        self.clientName = clientName
        self.step = step
        self.preview = preview
        self.stepLine = stepLine
    }

    /// Decodes `{client_name, step, preview, step_line?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        clientName = try json.decode(String.self, at: "client_name")
        step = try json.decode(FabricStep.self, at: "step")
        var rows: [StepDisplayRow] = []
        for element in try json.member("preview").elements() {
            rows.append(try element.decode(StepDisplayRow.self))
        }
        preview = rows
        stepLine = try json.decodeIfPresent(String.self, at: "step_line")
    }

    /// The sealed form.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = ["client_name": .string(clientName), "step": step.jsonValue(), "preview": .array(preview.map { $0.jsonValue() })]
        if let stepLine {
            object["step_line"] = .string(stepLine)
        }
        return .object(object)
    }

    /// The sentence with its slots filled: the app's name, the account's user ID, numbers as written.
    package func sentence(account: String) -> String {
        step.template.parts.map { part in
            switch part {
            case .text(let text): return text
            case .slot(.client): return clientName
            case .slot(.account): return account
            case .slot(let kind):
                for slot in step.slots where slot.kind == kind {
                    switch slot {
                    case .count(let value), .size(let value), .level(let value): return String(value)
                    case .client, .account: break
                    }
                }
                return ""
            }
        }.joined()
    }
}

/// One preview row of a step's display: a Fabric label and its value.
package struct StepDisplayRow: Sendable, Hashable, JSONCodable {
    /// The label, a Fabric constant ("Conversation", "Message").
    package let label: String
    /// The value.
    package let value: StepDisplayValue

    /// A row from its parts.
    package init(label: String, value: StepDisplayValue) {
        self.label = label
        self.value = value
    }

    /// Decodes `{label, conversation | person | text}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(String.self, at: "label")
        if let room = try json.decodeIfPresent(RoomId.self, at: "conversation") {
            value = .conversation(room)
        } else if let user = try json.decodeIfPresent(UserId.self, at: "person") {
            value = .person(user)
        } else {
            value = .text(try json.decode(String.self, at: "text"))
        }
    }

    /// The sealed form.
    package func jsonValue() -> JSONValue {
        switch value {
        case .conversation(let room): ["label": .string(label), "conversation": room.jsonValue()]
        case .person(let user): ["label": .string(label), "person": user.jsonValue()]
        case .text(let text): ["label": .string(label), "text": .string(text)]
        }
    }
}

/// A step display row's value.
package enum StepDisplayValue: Sendable, Hashable {
    /// A conversation, which the card names.
    case conversation(RoomId)
    /// A person, which the card names.
    case person(UserId)
    /// Text drawn as data: a Fabric constant, or the command's own content (a message, a new name).
    case text(String)
}

/// The sealed column of step displays: associated data `agent|access_step_display|display|<step id hex>`.
extension SealedColumn {
    /// `agent.access_step_display.display`.
    package static let stepDisplay = SealedColumn(module: .agentStatus, table: "access_step_display", column: "display")
}
