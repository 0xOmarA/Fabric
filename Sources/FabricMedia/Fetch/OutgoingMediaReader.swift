package import FabricAPI
package import FabricCore

/// The staged ciphertext of Fabric's own sent media, so the media repository imports it into its cache
/// instead of downloading what this device just uploaded (ES 1.5.7, MEDIA-10). Declared here, implemented by
/// DC's send pipeline (DC 12.5, 16).
///
/// DC keeps a successful send's staged ciphertext until `markImported` or 10,000 commits later, whichever
/// comes first, so `stagedFile` may answer `.confirmedAbsent` for an old send; the repository then downloads.
///
/// ```swift
/// if case .known(let staged) = await outgoing.stagedFile(for: uri) { ...import...; await outgoing.markImported(uri) }
/// ```
package protocol OutgoingMediaReader: Sendable {
    /// The staged ciphertext uploaded to `uri`: `.known` while DC still keeps it, `.confirmedAbsent` when no
    /// send of this device uploaded to `uri` or the file was released, `.unavailable` when the store cannot
    /// answer.
    func stagedFile(for uri: MxcUri) async -> Knowledge<OwnUpload>
    /// Tells DC the media repository holds the bytes of `uri` now, so the staged file may be deleted.
    func markImported(_ uri: MxcUri) async
}

/// One of this device's uploads as the repository may import it: its staged ciphertext and what the server received.
package struct OwnUpload: Sendable, Equatable {
    /// The staged ciphertext.
    package let staged: StagedCiphertext
    /// What the server holds at the URI.
    package let sent: OwnUploadForm

    /// An upload from its parts.
    package init(staged: StagedCiphertext, sent: OwnUploadForm) {
        self.staged = staged
        self.sent = sent
    }
}

/// What the server received for one of this device's uploads (C-13): only a file that went up in clear may be imported
/// as the bytes of a plain reference, since the server holds ciphertext for every other.
package enum OwnUploadForm: Sendable, Equatable {
    /// The staged ciphertext as-is (an encrypted room's file).
    case ciphertext
    /// The plaintext (an unencrypted room's file, a room photo).
    case plaintext
    /// Not recorded (a hold an older build wrote).
    case unrecorded
}
