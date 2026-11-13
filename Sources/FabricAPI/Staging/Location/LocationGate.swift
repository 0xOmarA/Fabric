package import FabricCrypto
internal import FabricCore
package import FabricJSON
package import Foundation

/// The one way staged ciphertext becomes something a send can upload (ES 1.5.7): `admit` reads the staged file back
/// through its key and checks it for a location, and only it makes a `CheckedCiphertext`, the one input of the send
/// record of a staged file (FabricSync's `StagedUpload`). So every path that stages a file for sending, the composer's
/// or one a program drives (agent access), checks it by construction, and a new path cannot forget to.
///
/// Which check runs is decided by the file's bytes, not only by what the caller declares it to be: a picture's
/// signature gets `LocationCheck`, a movie's or sound's (an ISO base media file that is not a HEIF or AVIF picture,
/// WAVE, AIFF, AVI, MPEG audio, ID3, Matroska and WebM, Ogg, FLAC, Core Audio, AMR) gets `MediaLocationCheck`, whatever
/// the caller called it; the containers that check does not read (Matroska, Ogg and FLAC, whose comments have a
/// standard `LOCATION` field, AVI, Core Audio, AMR) are unreadable, so refused. A file whose bytes match none
/// is checked as the caller declared it: a picture or media as such, a plain file (a document, pasted text) not at all,
/// since a file goes as it is.
///
/// ```swift
/// let checked = try LocationGate.admit(staged, as: .file)
/// let upload = try StagedUpload(checked, mimeType: mimeType)
/// ```
package enum LocationGate {
    /// `staged` admitted for upload when it carries no location; otherwise `.found` (a location is there) or
    /// `.unreadable` (metadata the check cannot read). A file that cannot be read back fails with `.file`.
    package static func admit(_ staged: StagedCiphertext, as declared: DeclaredContent) throws(LocationRefusal) -> CheckedCiphertext {
        try admit(staged, as: declared) { url throws(AttachmentRangeFailure) in
            do {
                return try FileByteSource(url: url)
            } catch {
                throw .unreadable
            }
        }
    }

    /// `admit(_:as:)` reading the staged file through `opening` (a test counts what is read).
    package static func admit(
        _ staged: StagedCiphertext, as declared: DeclaredContent,
        opening: (URL) throws(AttachmentRangeFailure) -> any JSONByteSource
    ) throws(LocationRefusal) -> CheckedCiphertext {
        let traces: Set<LocationTrace>
        do {
            traces = try self.traces(of: staged, as: declared, opening: opening)
        } catch {
            throw .file(error)
        }
        guard traces.isEmpty else {
            throw traces.contains(where: \.isFound) ? .found(traces) : .unreadable(traces)
        }
        return CheckedCiphertext(staged)
    }

    /// The bytes a signature is read from.
    static let signatureLength = 32

    /// What the check finds in the plaintext of `staged`. Its first `signatureLength` bytes are decrypted alone to tell
    /// what it is; a plain file (no picture or media signature, declared a file) is admitted with nothing more read, so
    /// a large document costs one small read. A picture or media is read through the attachment's key after the whole
    /// file's hash matched, as the check reads all of it anyway.
    static func traces(
        of staged: StagedCiphertext, as declared: DeclaredContent, opening: (URL) throws(AttachmentRangeFailure) -> any JSONByteSource
    ) throws(AttachmentRangeFailure) -> Set<LocationTrace> {
        let source = try opening(staged.file.url)
        let head = try AttachmentRangeReader.unverifiedHead(signatureLength, of: source, encryption: staged.encryption)
        let kind = ContentSignature.of(head) ?? declared
        guard kind != .file else {
            return []
        }
        let plaintext = StagedPlaintextSource(reader: try AttachmentRangeReader(source: source, encryption: staged.encryption))
        switch kind {
        case .picture: return LocationCheck.traces(in: plaintext)
        case .media: return MediaLocationCheck.traces(in: plaintext)
        case .file: return []
        }
    }
}

/// What a preparer stages a file as.
package enum DeclaredContent: Sendable, Equatable {
    /// A picture (any format ImageIO reads).
    case picture
    /// A video or a sound recording.
    case media
    /// Any other file, sent as it is.
    case file
}

/// Staged ciphertext `LocationGate` read back and found free of any location.
package struct CheckedCiphertext: Sendable, Equatable {
    /// The staged file.
    package let staged: StagedCiphertext

    /// Made only by `LocationGate`.
    fileprivate init(_ staged: StagedCiphertext) {
        self.staged = staged
    }

    /// The staged file's size.
    package var byteCount: UInt64 { staged.file.byteCount }

    /// Deletes the staged file.
    package func remove() {
        staged.remove()
    }
}

/// Why `LocationGate` did not admit a staged file.
package enum LocationRefusal: Error, Sendable, Equatable {
    /// It carries a location (these traces of one, and of metadata the check cannot read).
    case found(Set<LocationTrace>)
    /// It holds metadata the check cannot read (these traces), and no location the check could read.
    case unreadable(Set<LocationTrace>)
    /// The staged file could not be read back.
    case file(AttachmentRangeFailure)
}

/// The signatures that decide which check a staged file gets.
private enum ContentSignature {
    /// HEIF and AVIF brands: an ISO base media file that is a picture.
    static let pictureBrands: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs", "mif1", "msf1", "avif", "avis", "avci"]

    /// What `head` (a file's first bytes) is, or nil when no signature matches.
    static func of(_ head: [UInt8]) -> DeclaredContent? {
        func starts(_ prefix: [UInt8]) -> Bool { head.starts(with: prefix) }
        func text(_ range: Range<Int>) -> String? {
            range.upperBound <= head.count ? String(decoding: head[range], as: Unicode.ASCII.self) : nil
        }
        if starts([0xFF, 0xD8, 0xFF]) || starts([0x89, 0x50, 0x4E, 0x47]) || starts(Array("GIF8".utf8)) || starts([0x49, 0x49, 0x2A, 0])
            || starts([0x4D, 0x4D, 0, 0x2A]) || starts(Array("BM".utf8)) || starts([0xFF, 0x0A]) || starts(Array("8BPS".utf8))
            || (text(0..<4) == "RIFF" && text(8..<12) == "WEBP") || (text(4..<8) == "JXL ")
        {
            return .picture
        }
        if text(4..<8) == "ftyp", let brand = text(8..<12) {
            return pictureBrands.contains(brand) ? .picture : .media
        }
        if MovieLocationCheck.isMovie(head) || (text(0..<4) == "RIFF" && (text(8..<12) == "WAVE" || text(8..<12) == "AVI ")) || text(0..<4) == "FORM"
            || starts(Array("ID3".utf8)) || (head.count >= 2 && head[0] == 0xFF && head[1] & 0xE0 == 0xE0) || starts([0x1A, 0x45, 0xDF, 0xA3])
            || starts(Array("OggS".utf8)) || starts(Array("fLaC".utf8)) || starts(Array("caff".utf8)) || starts(Array("#!AMR".utf8))
        {
            return .media
        }
        return nil
    }
}
