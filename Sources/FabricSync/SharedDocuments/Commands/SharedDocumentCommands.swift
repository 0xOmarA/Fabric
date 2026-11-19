package import FabricJSON
package import FabricStore
package import FabricWork

/// Edits one shared server document with a typed patch (DC 12.1 "edit account data, tags, ignore, unignore,
/// power levels, space children, push rules"): imported as one `sync.sharedDocumentEdit` intent (or
/// `sync.identityDocumentEdit` for EI's documents) on the document's lane, with its local echo.
///
/// Submit it on `edit.lane`, so commands for one document keep their order through the inbox as well.
///
/// ```swift
/// let edit = try KeyedDocumentEdit(.ignoredUsers(.add(spammer)))
/// _ = try await submitter.submit(try Command(EditSharedDocumentCommand(edit), lane: edit.lane, origin: .ui))
/// ```
package struct EditSharedDocumentCommand: CommandPayload {
    /// `sync.editSharedDocument`.
    package static let kind = CommandKindID("sync.editSharedDocument")
    /// Version 2 adds the `activityLines` and `roomActivityLines` edits (DESIGN 3.8.8.6), version 3 an image's
    /// description (`ImagePackPatch.describeImage`): an older owner leaves such a command in the inbox for a build that
    /// knows it (backbone 10.3), and earlier versions' commands decode unchanged. Each command is written at the lowest
    /// version that expresses its edit (`writtenPayloadVersion`), so an older owner still imports every edit it knows.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 3)

    /// The lowest version that expresses the edit.
    package var writtenPayloadVersion: Int64? {
        edit.minimumPayloadVersion
    }

    /// The edit.
    package let edit: KeyedDocumentEdit

    /// A command for `edit`.
    package init(_ edit: KeyedDocumentEdit) {
        self.edit = edit
    }

    /// Decodes `{edit}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        edit = try json.decode(KeyedDocumentEdit.self, at: "edit")
    }

    /// Encodes `{edit}`.
    package func jsonValue() -> JSONValue {
        ["edit": edit.jsonValue()]
    }
}

/// The user's "replace this entry" on an edit parked with `documentNeedsAttention` (DC 13.2, section 22 row
/// 22.4): the patch overwrites the entry Fabric cannot decode, merged onto a copy fetched again. "Cancel" is the
/// engine's ordinary cancel of the intent.
///
/// ```swift
/// _ = try await submitter.submit(try Command(ReplaceUndecodableEntryCommand(intent: parked), lane: .independent, origin: .ui))
/// ```
package struct ReplaceUndecodableEntryCommand: CommandPayload {
    /// `sync.replaceUndecodableEntry`.
    package static let kind = CommandKindID("sync.replaceUndecodableEntry")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The parked edit.
    package let intent: IntentID

    /// A command for the parked edit `intent`.
    package init(intent: IntentID) {
        self.intent = intent
    }

    /// Decodes `{intent}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        intent = try IntentIDText.decode(json.member("intent"))
    }

    /// Encodes `{intent}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description)]
    }
}
