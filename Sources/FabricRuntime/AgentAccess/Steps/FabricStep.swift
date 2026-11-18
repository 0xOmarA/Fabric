package import FabricCore
package import FabricJSON

/// A question Fabric asks in its step sheet before a prepared command is submitted (agent access 4.7). A pure value in
/// FabricRuntime, `JSONCodable`, so the agent stores it and the app decodes it with no agent-access code: the app renders
/// every step with one generic sheet and notice.
///
/// The sentence's slots take only the client, the user's own account and numbers; another person's or a server's
/// identifier (a room ID, a user ID, a file name) has no slot kind, so it can only be a labelled row, drawn as data and
/// never inside the sentence (4.9). The initialiser refuses a template that names a slot the step gives no value for,
/// and the template refuses a placeholder that is not a slot kind (AA-T20).
///
/// ```swift
/// let step = try FabricStep(
///     kind: StepKindName("first_contact"), template: StepTemplate("{client} wants to start a conversation with this person. Fabric has not looked them up yet."),
///     slots: [.client], rows: [StepRow(label: .person, value: .user(bob))], preparedCommand: .shown, confirm: .send,
///     confirmStyle: .standard)
/// ```
package struct FabricStep: Sendable, Hashable, JSONCodable {
    /// The step's name (`first_contact`), for the activity log and tests.
    package let kind: StepKindName
    /// Fabric's sentence with typed slots.
    package let template: StepTemplate
    /// The values the sentence's slots take, one per slot kind it names.
    package let slots: [StepSlot]
    /// Labelled rows under the sentence, where other people's identifiers and file names appear.
    package let rows: [StepRow]
    /// Whether the sheet shows the prepared command through its kind's `CommandPreview`; the framework stores `.shown`
    /// for every payload whose class needs a step (4.2), whatever the body wrote.
    package let preparedCommand: PreparedCommandDisplay
    /// The Allow button's title, from a closed set.
    package let confirm: StepConfirmTitle
    /// How Allow is drawn.
    package let confirmStyle: StepConfirmStyle

    /// A step; a template slot with no value in `slots`, or two values of one slot kind, is refused.
    package init(
        kind: StepKindName, template: StepTemplate, slots: [StepSlot], rows: [StepRow], preparedCommand: PreparedCommandDisplay,
        confirm: StepConfirmTitle, confirmStyle: StepConfirmStyle
    ) throws(StepTemplateFault) {
        let given = slots.map(\.kind)
        guard Set(given).count == given.count else {
            throw .duplicateSlot
        }
        for slot in template.slotKinds where !given.contains(slot) {
            throw .missingSlot(slot)
        }
        self.kind = kind
        self.template = template
        self.slots = slots
        self.rows = rows
        self.preparedCommand = preparedCommand
        self.confirm = confirm
        self.confirmStyle = confirmStyle
    }

    /// This step with the prepared command shown: what the framework stores for a payload whose class needs a step.
    package var showingPreparedCommand: FabricStep {
        FabricStep(
            checked: kind, template: template, slots: slots, rows: rows, preparedCommand: .shown, confirm: confirm, confirmStyle: confirmStyle)
    }

    /// A step whose parts were already checked.
    private init(
        checked kind: StepKindName, template: StepTemplate, slots: [StepSlot], rows: [StepRow], preparedCommand: PreparedCommandDisplay,
        confirm: StepConfirmTitle, confirmStyle: StepConfirmStyle
    ) {
        self.kind = kind
        self.template = template
        self.slots = slots
        self.rows = rows
        self.preparedCommand = preparedCommand
        self.confirm = confirm
        self.confirmStyle = confirmStyle
    }

    /// Decodes `{kind, template, slots, rows, prepared_command, confirm, confirm_style}`, checking the template again.
    package init(json: JSONView) throws(JSONDecodingError) {
        let template: StepTemplate
        do {
            template = try StepTemplate(text: try json.decode(String.self, at: "template"))
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.template")))
        }
        let kind = try json.decode(StepKindName.self, at: "kind")
        let slots = try json.decode([StepSlot].self, at: "slots")
        let rows = try json.decode([StepRow].self, at: "rows")
        let preparedCommand = try json.decode(PreparedCommandDisplay.self, at: "prepared_command")
        let confirm = try json.decode(StepConfirmTitle.self, at: "confirm")
        let confirmStyle = try json.decode(StepConfirmStyle.self, at: "confirm_style")
        do throws(StepTemplateFault) {
            try self.init(
                kind: kind, template: template, slots: slots, rows: rows, preparedCommand: preparedCommand, confirm: confirm,
                confirmStyle: confirmStyle)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.slots")))
        }
    }

    /// Encodes the step.
    package func jsonValue() -> JSONValue {
        [
            "kind": kind.jsonValue(), "template": .string(template.text), "slots": slots.jsonValue(), "rows": rows.jsonValue(),
            "prepared_command": preparedCommand.jsonValue(), "confirm": confirm.jsonValue(), "confirm_style": confirmStyle.jsonValue(),
        ]
    }
}

/// A step's name (agent access 4.7): snake_case, from the tool's file or the framework.
package struct StepKindName: Sendable, Hashable, JSONCodable {
    /// The framework's own step before a file from this Mac is read (7.7).
    package static let fileFromThisMac = StepKindName(checked: "file_from_this_mac")

    /// The name.
    package let rawValue: String

    /// A name from a literal in a tool's file; anything but `[a-z][a-z0-9_]{0,63}` is refused.
    package init(_ text: String) throws(StepTemplateFault) {
        guard Self.isValid(text) else {
            throw .invalidKind
        }
        rawValue = text
    }

    /// A name known to be valid.
    private init(checked text: String) {
        rawValue = text
    }

    /// Decodes a valid name.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        guard Self.isValid(text) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.kind")))
        }
        rawValue = text
    }

    /// The name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }

    /// Whether `text` is `[a-z][a-z0-9_]{0,63}`.
    private static func isValid(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, (0x61...0x7A).contains(first), bytes.count <= 64 else {
            return false
        }
        return bytes.allSatisfy { (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5F }
    }
}

/// Fabric's sentence of a step (agent access 4.7): literal text with `{client}`, `{account}`, `{count}`, `{size}` or
/// `{level}` placeholders. A placeholder that is not one of those slot kinds (`{person}`, `{room}`) is refused, so a
/// value another person chose can never reach the sentence.
package struct StepTemplate: Sendable, Hashable {
    /// One piece of the sentence.
    package enum Part: Sendable, Hashable {
        /// Literal text.
        case text(String)
        /// A slot the app fills at display time.
        case slot(StepSlotKind)
    }

    /// The template as written.
    package let text: String
    /// Its pieces in order.
    package let parts: [Part]

    /// A template from a literal in the tool's or the framework's file.
    package init(_ literal: StaticString) throws(StepTemplateFault) {
        try self.init(text: literal.description)
    }

    /// A template from stored text, checked as a literal is.
    init(text: String) throws(StepTemplateFault) {
        var parts: [Part] = []
        var literal = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            literal += rest[rest.startIndex..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                throw .unclosedPlaceholder
            }
            let name = String(rest[rest.index(after: open)..<close])
            guard let slot = StepSlotKind(rawValue: name) else {
                throw .notASlot
            }
            if !literal.isEmpty {
                parts.append(.text(literal))
                literal = ""
            }
            parts.append(.slot(slot))
            rest = rest[rest.index(after: close)...]
        }
        guard !rest.contains("}") else {
            throw .unclosedPlaceholder
        }
        literal += rest
        if !literal.isEmpty {
            parts.append(.text(literal))
        }
        self.text = text
        self.parts = parts
    }

    /// The slot kinds the sentence names.
    package var slotKinds: Set<StepSlotKind> {
        Set(
            parts.compactMap { part in
                guard case .slot(let kind) = part else {
                    return nil
                }
                return kind
            })
    }
}

/// What a step sentence's slot may hold (agent access 4.7): the client, the user's own account, and numbers. There is
/// deliberately no kind for a person, a room or a name.
package enum StepSlotKind: String, Sendable, Hashable, CaseIterable {
    /// The measured client's display name, filled by the app from the client's verified row.
    case client
    /// The user's own account the step is on.
    case account
    /// A count.
    case count
    /// A size in bytes, which the app formats.
    case size
    /// A power level.
    case level
}

/// A value of one slot (agent access 4.7).
package enum StepSlot: Sendable, Hashable, JSONCodable {
    /// The client; the app fills the name.
    case client
    /// The user's own account; the app fills it.
    case account
    /// A count.
    case count(Int64)
    /// A size in bytes.
    case size(bytes: Int64)
    /// A power level.
    case level(Int64)

    /// The slot kind the value fills.
    package var kind: StepSlotKind {
        switch self {
        case .client: .client
        case .account: .account
        case .count: .count
        case .size: .size
        case .level: .level
        }
    }

    /// Decodes `{slot, value?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let name = try json.decode(String.self, at: "slot")
        switch StepSlotKind(rawValue: name) {
        case .client: self = .client
        case .account: self = .account
        case .count: self = .count(try json.decode(Int64.self, at: "value"))
        case .size: self = .size(bytes: try json.decode(Int64.self, at: "value"))
        case .level: self = .level(try json.decode(Int64.self, at: "value"))
        case nil: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.slot")))
        }
    }

    /// Encodes `{slot, value?}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .client, .account: ["slot": .string(kind.rawValue)]
        case .count(let value), .size(let value), .level(let value): ["slot": .string(kind.rawValue), "value": value.jsonValue()]
        }
    }
}

/// One labelled row under a step's sentence (agent access 4.7): where another person's identifier, a conversation or a
/// file name appears, drawn as data in its own row.
package struct StepRow: Sendable, Hashable, JSONCodable {
    /// The row's label, from a closed set.
    package let label: StepRowLabel
    /// The row's value.
    package let value: StepRowValue

    /// A row.
    package init(label: StepRowLabel, value: StepRowValue) {
        self.label = label
        self.value = value
    }

    /// Decodes `{label, value}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        label = try json.decode(StepRowLabel.self, at: "label")
        value = try json.decode(StepRowValue.self, at: "value")
    }

    /// Encodes `{label, value}`.
    package func jsonValue() -> JSONValue {
        ["label": label.jsonValue(), "value": value.jsonValue()]
    }
}

/// A step row's label (agent access 4.7, 7.7, 15.10).
package enum StepRowLabel: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// Person.
    case person
    /// Conversation.
    case conversation
    /// File.
    case file
    /// Folder.
    case folder
    /// To (the conversation a file goes to).
    case to
    /// Device.
    case device
    /// Invited by (the person whose invitation a join accepts, agent access 15.10, 15.11).
    case invitedBy

    /// Decodes the label's name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let label = StepRowLabel(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.rowLabel")))
        }
        self = label
    }

    /// The label's name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// A step row's value: an identifier the app resolves a name for at display time, or text drawn as data.
package enum StepRowValue: Sendable, Hashable, JSONCodable {
    /// A person.
    case user(UserId)
    /// A conversation.
    case room(RoomId)
    /// Text drawn as data in its row (a file's name, its folder, a device ID), never inside the sentence.
    case data(String)

    /// Decodes `{user}`, `{room}` or `{data}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let user = try json.decodeIfPresent(UserId.self, at: "user") {
            self = .user(user)
        } else if let room = try json.decodeIfPresent(RoomId.self, at: "room") {
            self = .room(room)
        } else {
            self = .data(try json.decode(String.self, at: "data"))
        }
    }

    /// Encodes the value under its kind.
    package func jsonValue() -> JSONValue {
        switch self {
        case .user(let user): ["user": user.jsonValue()]
        case .room(let room): ["room": room.jsonValue()]
        case .data(let text): ["data": .string(text)]
        }
    }
}

/// Whether the step sheet shows the prepared command (agent access 4.7).
package enum PreparedCommandDisplay: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// The sheet renders the command's `CommandPreview`.
    case shown
    /// The sheet shows only the sentence and rows.
    case hidden

    /// Decodes the name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = PreparedCommandDisplay(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.preparedCommand")))
        }
        self = value
    }

    /// The name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// The Allow button's title (agent access 4.7): a closed set.
package enum StepConfirmTitle: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// Allow.
    case allow
    /// Send.
    case send
    /// Leave.
    case leave
    /// Delete.
    case delete
    /// Verify.
    case verify

    /// Decodes the name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = StepConfirmTitle(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.confirm")))
        }
        self = value
    }

    /// The name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// How the Allow button is drawn (agent access 4.7).
package enum StepConfirmStyle: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// The standard style.
    case standard
    /// The destructive style.
    case destructive

    /// Decodes the name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = StepConfirmStyle(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.step.confirmStyle")))
        }
        self = value
    }

    /// The name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// Why a step or its template was refused (agent access 4.7, AA-T20).
package enum StepTemplateFault: Error, Sendable, Hashable {
    /// A placeholder that is not a slot kind: a value another person or server chose can never be a slot.
    case notASlot
    /// A `{` without its `}`, or a stray `}`.
    case unclosedPlaceholder
    /// The template names a slot the step gives no value for.
    case missingSlot(StepSlotKind)
    /// Two values of one slot kind.
    case duplicateSlot
    /// A step kind name outside `[a-z][a-z0-9_]{0,63}`.
    case invalidKind
}
