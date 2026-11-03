/// The MIME type of a staged file that is not an image, from its first bytes (AA 7.7): an agent's file has no name the
/// framework trusts and AVFoundation stays out of the agent (G3), so the common containers are recognised by their
/// signatures, video and audio included, and sent as `m.file` with that type. Anything else is
/// `application/octet-stream`.
enum ByteSignatures {
    /// How many leading bytes the table reads.
    static let prefixLength = 16

    /// The MIME type the first bytes of a file name.
    static func mimeText(of prefix: [UInt8]) -> String {
        rows.first { $0.matches(prefix) }?.mimeText ?? FileType.octetStream
    }

    /// The table, most specific first.
    private static let rows: [SignatureRow] = [
        SignatureRow(at: 4, Array("ftypqt  ".utf8), "video/quicktime"),
        SignatureRow(at: 4, Array("ftypM4A ".utf8), "audio/mp4"),
        SignatureRow(at: 4, Array("ftyp".utf8), "video/mp4"),
        SignatureRow(at: 0, [0x1A, 0x45, 0xDF, 0xA3], "video/webm"),
        SignatureRow(at: 0, Array("OggS".utf8), "audio/ogg"),
        SignatureRow(at: 0, Array("fLaC".utf8), "audio/flac"),
        SignatureRow(at: 0, Array("ID3".utf8), "audio/mpeg"),
        SignatureRow(at: 0, [0xFF, 0xFB], "audio/mpeg"),
        SignatureRow(at: 8, Array("WAVE".utf8), "audio/wav"),
        SignatureRow(at: 8, Array("AVI ".utf8), "video/x-msvideo"),
        SignatureRow(at: 0, Array("%PDF-".utf8), "application/pdf"),
        SignatureRow(at: 0, [0x50, 0x4B, 0x03, 0x04], "application/zip"),
        SignatureRow(at: 0, [0x1F, 0x8B], "application/gzip"),
    ]
}

/// One signature: these bytes at this offset.
private struct SignatureRow {
    /// Where the bytes start.
    let offset: Int
    /// The bytes.
    let bytes: [UInt8]
    /// The MIME type they name.
    let mimeText: String

    /// A row.
    init(at offset: Int, _ bytes: [UInt8], _ mimeText: String) {
        self.offset = offset
        self.bytes = bytes
        self.mimeText = mimeText
    }

    /// Whether `prefix` carries the signature.
    func matches(_ prefix: [UInt8]) -> Bool {
        prefix.count >= offset + bytes.count && Array(prefix[offset..<(offset + bytes.count)]) == bytes
    }
}
