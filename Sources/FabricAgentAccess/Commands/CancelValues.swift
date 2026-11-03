package import FabricJSON
internal import FabricSync
package import FabricWork

/// How the gateway's cancel route builds an imported command's cancel value from the command's own payload (agent
/// access 4.2 rule 5, 7.3): one builder per kind whose `CancelRule` names a cancel kind, each typed by the two
/// payload types, so only the gateway builds a cancel value and only a value of the kind the registration names.
package struct CancelValues: Sendable {
    /// The builders by the cancelled kind.
    private let builders: [CommandKindID: CancelValueBuilder]

    /// The builders `builders`; a builder whose target's `CancelRule` does not name its cancel kind is left out, so a
    /// test of the production table finds it missing.
    package init(_ builders: [CancelValueBuilder]) {
        var table: [CommandKindID: CancelValueBuilder] = [:]
        for builder in builders where builder.matchesItsRule {
            table[builder.target] = builder
        }
        self.builders = table
    }

    /// The production kinds: a queued or waiting send is cancelled with `sync.cancelOutgoing`.
    package static let production = CancelValues([
        CancelValueBuilder(SendRoomEventCommand.self) { send in CancelOutgoingCommand(room: send.room, item: send.transaction) }
    ])

    /// The kinds this table cancels after import.
    package var cancellableKinds: Set<CommandKindID> {
        Set(builders.keys)
    }

    /// The cancel value of an imported command of `kind` whose payload is `payload`, or `nil` when the kind has no
    /// cancel rule or the payload does not decode as the kind's.
    func cancelValue(of kind: CommandKindID, payload: JSONValue) -> PreparedCommand? {
        builders[kind]?.build(payload)
    }
}

/// One kind's cancel-value builder.
package struct CancelValueBuilder: Sendable {
    /// The cancelled kind.
    let target: CommandKindID
    /// Whether the target's `CancelRule` names the kind this builder makes.
    let matchesItsRule: Bool
    /// Builds the cancel value from the target's payload.
    let build: @Sendable (JSONValue) -> PreparedCommand?

    /// The builder of `Cancel` values for imported `Target` commands.
    package init<Target: RegisteredCommandPayload, Cancel: RegisteredCommandPayload>(
        _ target: Target.Type, _ make: @escaping @Sendable (Target) -> Cancel
    ) {
        self.target = Target.kind
        matchesItsRule = Target.cancelRule == .command(Cancel.kind)
        build = { json in
            guard let document = try? JSONDocument.parse(json.encoded()), let payload = try? Target(json: document.root),
                let version = try? PayloadVersionRange(Cancel.payloadVersions).current
            else {
                return nil
            }
            let cancel = make(payload)
            return PreparedCommand(
                kind: Cancel.kind, payloadVersion: version, lane: .independent, payload: cancel.jsonValue(), actionClass: cancel.actionClass,
                submission: Cancel.submission, consent: Cancel.consent)
        }
    }
}
