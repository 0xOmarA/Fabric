internal import FabricAPI
package import FabricCore
import Foundation

/// The repository's work beyond the fetch machine: opening files for other frameworks, redaction eviction,
/// the launch sweep, memory pressure and URL previews.
extension MediaRepository {
    /// A readable file of cached bytes for AVFoundation, Quick Look, Open With or saving: the cache file of
    /// plain media, a decrypted `0600` temporary file of an encrypted attachment that the caller closes.
    /// No authenticated URL ever leaves the repository (C92).
    package nonisolated func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext {
        try await AttachmentReader.plaintext(of: media, use: .openFile, area: dependencies.temporary, census: dependencies.census)
    }

    /// Evicts every cached representation of the redacted event's media (MEDIA-09), from disk and memory,
    /// and resets the state machines of those resources. The `edge.mediaEviction` job calls this with the
    /// URIs of DC's durable redaction marks.
    package func evict(_ uris: [MxcUri]) async throws(MediaStorageFailure) {
        let cache = dependencies.cache
        for uri in uris {
            for digest in MediaKeyDigest.all(of: uri) {
                try await cache.remove(digest)
            }
        }
        let affected = Set(uris)
        let keys = keysWithURI(in: affected)
        for key in keys {
            await dependencies.decoded.remove(key)
            resetToIdle(key)
        }
    }

    /// The launch sweep, after the first frame (ES 1.5.3, 1.5.6): cache files without rows, rows without
    /// files, partial downloads beyond the allowance, and temporary plaintext of processes that ended.
    package func sweepAfterLaunch() async throws(MediaStorageFailure) -> SweepReport {
        dependencies.temporary.sweepStale()
        return try await dependencies.cache.sweep()
    }

    /// The app was hidden: decoded images purge to half (ES 1.5.3).
    package func applicationHidden() async {
        await dependencies.decoded.purge(.appHidden)
    }

    /// The preview of a permitted URL (ES 1.5.8): fetched once per session through the authenticated
    /// `preview_url`, at visible priority. A failure renders nothing.
    package func linkPreview(_ permit: PreviewPermit) async -> LinkPreviewOutcome {
        if let known = previews[permit.url] {
            return known
        }
        let outcome = await fetchPreview(permit.url, generation: endpointGeneration)
        previews[permit.url] = outcome
        return outcome
    }

    /// Downloads and parses one preview into a temporary file that is deleted afterwards.
    private nonisolated func fetchPreview(_ url: PreviewURL, generation: MediaEndpointGeneration) async -> LinkPreviewOutcome {
        let file: TemporaryPlaintext
        do {
            file = try dependencies.temporary.create()
        } catch {
            return .unavailable(.storage(error))
        }
        defer { file.close() }
        let request = DownloadRequest(
            scope: dependencies.scope, download: MediaLocator(generation: generation).preview(url),
            options: SendOptions(priority: .visible, trace: .random()))
        do {
            _ = try await dependencies.transfers.download(
                request, into: DownloadTarget(destination: file.url), progress: TransferID(owner: "preview", part: .original))
        } catch {
            return .unavailable(.network(error))
        }
        guard let body = try? Data(contentsOf: file.url), let preview = LinkPreview(url: url, body: body) else {
            return .unavailable(.empty)
        }
        return .preview(preview)
    }

    /// The resources whose URI is in `uris`.
    private func keysWithURI(in uris: Set<MxcUri>) -> [MediaResourceKey] {
        recordKeys.filter { uris.contains($0.uri) }
    }
}
