package import FabricCore

/// Display facts for the sidebar row that opens a mention.
package struct SidebarMentionRow {
    /// The stable event identity while results come and go around this row.
    package let id: EventId
    /// The conversation and time shown above the message.
    package let context: String
    /// The sender's visible name.
    package let sender: String
    /// The message preview, including any decryption status.
    package let body: String
    /// The source address of the sender's photo, when known.
    package let address: MxcUri?
    /// The account's current picture or generated portrait.
    package let picture: AvatarContent

    /// A row's display data. Callers supply the permitted action separately.
    package init(id: EventId, context: String, sender: String, body: String, address: MxcUri?, picture: AvatarContent) {
        self.id = id
        self.context = context
        self.sender = sender
        self.body = body
        self.address = address
        self.picture = picture
    }
}
