package import FabricCore
internal import FabricCrypto
package import Foundation

/// The names the media cache gives the files of one content URI, and their removal without the cache's index (ES 1.5.3
/// "Redactions evict"): a deleted message's picture, video, audio or file and its thumbnails go from the cache folder
/// by whichever process applied the deletion, the background part included, which does not link the media cache.
///
/// A cache file is named by the lower-case hexadecimal SHA-256 of its key's encoding, `fabric-media-key-v1`, the
/// source kind, the URI and the variant (FabricMedia's `MediaResourceKey.encoding`); a deletion knows the URIs but not
/// which representations were fetched, so every name of every source kind and variant goes: the original, the
/// sender's thumbnail, and each server thumbnail bucket, still and animated. FabricMedia's tests pin these names to
/// `MediaKeyDigest.all(of:)`, the digests the cache itself writes.
///
/// ```swift
/// let removed = MediaCacheFiles.remove(of: uris, in: paths.account(key).mediaCache)
/// ```
package enum MediaCacheFiles {
    /// Every name a cache file of `uri` can have, as `MediaKeyDigest.hex` writes it.
    package static func names(of uri: MxcUri) -> [String] {
        let thumbnails = ThumbnailBucket.allCases.flatMap { bucket in
            ["still", "animated"].map { animation in
                "thumbnail \(bucket.width)x\(bucket.height) \(bucket.method == .crop ? "crop" : "scale") \(animation)"
            }
        }
        let variants = ["original", "sender-thumbnail"] + thumbnails
        return ["plain", "encrypted"].flatMap { kind in
            variants.map { variant in
                SHA256Digest.hash(Array("fabric-media-key-v1\n\(kind)\n\(uri.rawValue)\n\(variant)".utf8))
                    .map { byte in String(byte, radix: 16).leftPadded(to: 2) }.joined()
            }
        }
    }

    /// Removes from the cache folder `directory` every file of `uris`, with its partial download (`.<name>.download`)
    /// and that download's resume record (`.<name>.download-resume`), without the index: a row left without its file
    /// is deleted at its next lookup or by the next launch sweep. Returns the names it removed; a file already gone is
    /// not one.
    package static func remove(of uris: [MxcUri], in directory: URL) -> [String] {
        var removed: [String] = []
        for uri in uris {
            for name in names(of: uri) {
                for file in [name, ".\(name).download", ".\(name).download-resume"] {
                    if (try? FileManager.default.removeItem(at: directory.appending(path: file, directoryHint: .notDirectory))) != nil {
                        removed.append(file)
                    }
                }
            }
        }
        return removed
    }
}

extension String {
    /// The text with `"0"` added before it up to `length` characters.
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
