internal import FabricCore
internal import FabricJSON
internal import FabricMCP

/// `fabric://media/{handle}` (agent access 9, 7.6): the bytes of an attachment `read_messages` gave a handle for, as a
/// blob with its MIME type, reached only through its template. A handle works only for the client and the approval it
/// was issued to, for an hour of one agent start; each read resolves the message again under the grant now, so a
/// deleted message or a conversation the grant hides reads like an unknown resource. Nothing changes it.
enum MediaResource: AccessResource {
    /// The template.
    static let template: StaticString = "fabric://media/{handle}"
    /// The title.
    static let title: StaticString = "Attachment"
    /// The media's own type.
    static let mimeType = ResourceMIMEType.media
    /// Reached through its template.
    static let listing = ResourceListingRule.templateOnly
    /// The bytes never change.
    static let changedBy: [EventKindName] = []
    /// A media read under `read_messages`' scope and rate class.
    static let read = ResourceRead.media(issuedBy: ReadMessages.self)
}
