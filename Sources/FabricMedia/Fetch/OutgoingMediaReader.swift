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
    func stagedFile(for uri: MxcUri) async -> Knowledge<StagedCiphertext>
    /// Tells DC the media repository holds the bytes of `uri` now, so the staged file may be deleted.
    func markImported(_ uri: MxcUri) async
}
