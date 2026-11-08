import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation

/// The corpus's files (DESIGN.md 5.2): photos of abstract shapes (no faces), a PDF, an audio file and stickers, each
/// made from a seed by `CorpusFileBytes`, so every corpus build holds the same bytes.
enum CorpusFile {
    /// A photo of `width` by `height` pixels: a field and three shapes in colours the seed picks.
    case photo(seed: Int, width: Int, height: Int)
    /// A one-page PDF.
    case pdf(seed: Int)
    /// One second of a quiet tone as a WAV file.
    case audio
    /// A 128-pixel sticker: one shape on a clear field.
    case sticker(seed: Int)

    /// The bytes.
    func bytes() -> [UInt8] {
        switch self {
        case .photo(let seed, let width, let height): Self.picture(seed: seed, width: width, height: height, clear: false)
        case .sticker(let seed): Self.picture(seed: seed, width: 128, height: 128, clear: true)
        case .pdf(let seed):
            CorpusFileBytes.pdf([
                CorpusRectangle(x: 72, y: 680, width: 468, height: 40, colour: Self.colour(seed, 1)),
                CorpusRectangle(x: 72, y: 620, width: 400, height: 12, colour: CorpusColour(red: 150, green: 150, blue: 150)),
                CorpusRectangle(x: 72, y: 590, width: 340, height: 12, colour: CorpusColour(red: 150, green: 150, blue: 150)),
                CorpusRectangle(x: 72, y: 560, width: 280, height: 12, colour: CorpusColour(red: 150, green: 150, blue: 150)),
            ])
        case .audio: CorpusFileBytes.wav()
        }
    }

    /// The MIME type.
    var mimeType: String {
        switch self {
        case .photo, .sticker: "image/png"
        case .pdf: "application/pdf"
        case .audio: "audio/wav"
        }
    }

    /// The pixel size of an image; `nil` for a file that is no image.
    var pixelSize: CorpusPixelSize? {
        switch self {
        case .photo(_, let width, let height): CorpusPixelSize(width: width, height: height)
        case .sticker: CorpusPixelSize(width: 128, height: 128)
        case .pdf, .audio: nil
        }
    }

    /// The colours shapes are drawn in: saturated, distinct hues.
    private static let palette: [CorpusColour] = [
        CorpusColour(red: 51, green: 115, blue: 217), CorpusColour(red: 242, green: 153, blue: 38), CorpusColour(red: 64, green: 179, blue: 115),
        CorpusColour(red: 166, green: 77, blue: 191), CorpusColour(red: 230, green: 77, blue: 89), CorpusColour(red: 38, green: 166, blue: 191),
        CorpusColour(red: 242, green: 217, blue: 64), CorpusColour(red: 102, green: 102, blue: 115),
    ]

    /// The colour of shape `index` of the picture `seed` (0 is the field).
    private static func colour(_ seed: Int, _ index: Int) -> CorpusColour {
        palette[(seed * 3 + index * 5) % palette.count]
    }

    /// A picture of a field and three shapes (or, `clear`, one shape on a clear field): circles and rounded squares
    /// placed by the seed.
    private static func picture(seed: Int, width: Int, height: Int, clear: Bool) -> [UInt8] {
        let side = min(width, height)
        let shapes: [CorpusShape] = (1...(clear ? 1 : 3)).map { index in
            let extent = clear ? side * 4 / 5 : side * (3 + index) / 10
            let left = clear ? (width - extent) / 2 : (seed * 37 + index * 53) % max(width - extent, 1)
            let top = clear ? (height - extent) / 2 : (seed * 29 + index * 71) % max(height - extent, 1)
            return CorpusShape(left: left, top: top, extent: extent, round: (seed + index).isMultiple(of: 2), colour: colour(seed, index))
        }
        let field = clear ? CorpusColour.clear : colour(seed, 0)
        return CorpusFileBytes.png(width: width, height: height) { pixel in
            shapes.last { $0.contains(pixel) }?.colour ?? field
        }
    }
}

/// One shape of a corpus picture: a circle, or a square with rounded corners.
private struct CorpusShape {
    /// The left edge.
    let left: Int
    /// The top edge.
    let top: Int
    /// The side (or the diameter).
    let extent: Int
    /// A circle when true, a rounded square otherwise.
    let round: Bool
    /// The fill.
    let colour: CorpusColour

    /// Whether `pixel`'s centre lies inside.
    func contains(_ pixel: CorpusPixel) -> Bool {
        let x = Double(pixel.x - left) + 0.5
        let y = Double(pixel.y - top) + 0.5
        let size = Double(extent)
        guard x >= 0, y >= 0, x <= size, y <= size else {
            return false
        }
        let radius = round ? size / 2 : size / 5
        let cornerX = min(max(x, radius), size - radius)
        let cornerY = min(max(y, radius), size - radius)
        return (x - cornerX) * (x - cornerX) + (y - cornerY) * (y - cornerY) <= radius * radius
    }
}

/// An image's size in pixels.
struct CorpusPixelSize {
    /// The width.
    let width: Int
    /// The height.
    let height: Int
}

/// A file as a peer uploads it to its world: the bytes hosted (encrypted with a key of the corpus's own for an
/// encrypted room, as a client encrypts an attachment) and the `url` or `file` member the event names them by.
struct HostedCorpusFile {
    /// The member of the event's content that locates the bytes: `url` with the URI, or `file` with the encrypted
    /// file's description.
    let location: JSONObject.Member
    /// The plaintext's size in bytes.
    let size: Int
    /// The `mxc://` URI the bytes are held under, which a read of them names.
    let uri: String

    /// Hosts `file` on `media`, under `name`, encrypted when `encrypted`; `seed` makes the attachment key.
    static func host(_ file: CorpusFile, named name: String, on media: DesignMedia, encrypted: Bool, seed: UInt64) throws -> HostedCorpusFile {
        let plaintext = file.bytes()
        guard encrypted else {
            let url = media.host(plaintext, contentType: file.mimeType, fileName: name)
            return HostedCorpusFile(location: JSONObject.Member(key: "url", value: .string(url)), size: plaintext.count, uri: url)
        }
        var sink = MemoryAttachmentSink()
        var generator = SeededGenerator(seed: seed)
        let encryption = try AttachmentCipher.encrypt(source: MemoryByteSource(data: Data(plaintext)), into: &sink, using: &generator)
        let url = media.host(sink.bytes, contentType: "application/octet-stream", fileName: name)
        let described: JSONValue = [
            "url": .string(url),
            "key": ["kty": "oct", "key_ops": ["encrypt", "decrypt"], "alg": "A256CTR", "k": .string(encryption.key.revealJWKKey()), "ext": true],
            "iv": .string(encryption.ivBase64), "hashes": ["sha256": .string(encryption.sha256Base64)], "v": "v2",
        ]
        return HostedCorpusFile(location: JSONObject.Member(key: "file", value: described), size: plaintext.count, uri: url)
    }
}

/// SplitMix64: the corpus's attachment keys and IVs, the same every build.
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator from `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next 64 bits.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
