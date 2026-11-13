import AVFoundation
import Foundation

/// Video and audio files with a planted location, for the location tests (ES 1.5.7). A video is a QuickTime or MPEG-4
/// file built box by box here (four uncompressed 16 × 16 frames, which AVFoundation reads as a video track), its
/// location planted where cameras and phones write it: QuickTime's `©xyz`, the metadata items
/// `com.apple.quicktime.location.ISO6709` and `….location.name`, and 3GPP's `loci`. A recording is a WAVE file built by
/// hand, made an `.m4a` with a location by AVFoundation's own export, as a phone's voice memo carries one.
enum MovieFixtures {
    /// The planted position in ISO 6709.
    static let iso6709 = "+51.4780+013.4092+432.100/"
    /// The planted place.
    static let place = "Klein Fabrikstadt"

    /// Where a fixture's location is planted.
    enum Planting: Sendable {
        /// Nowhere.
        case none
        /// QuickTime's `©xyz` user data and the location metadata items.
        case quickTime
        /// 3GPP's `loci` box.
        case loci
    }

    /// A video of four uncompressed frames in a QuickTime (`qt  `) or MPEG-4 (`mp42`) file.
    static func movie(brand: String, location: Planting) -> Data {
        let width = 16
        let height = 16
        let frames = 4
        let timescale = 600
        let frameDuration = 150
        let frame = [UInt8](repeating: 0x80, count: width * height * 2)
        let ftyp = box("ftyp", Array(brand.utf8) + be32(0) + Array(brand.utf8))
        let mdat = box("mdat", Array((0..<frames).map { _ in frame }.joined()))
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].flatMap(be32)
        let zeros = { (count: Int) in [UInt8](repeating: 0, count: count) }
        let mvhd = full(
            "mvhd", be32(0) + be32(0) + be32(timescale) + be32(frames * frameDuration) + be32(0x10000) + be16(0x100) + zeros(10) + matrix
                + zeros(24) + be32(2))
        let tkhd = full(
            "tkhd", be32(0) + be32(0) + be32(1) + be32(0) + be32(frames * frameDuration) + zeros(8) + zeros(8) + matrix + be32(width << 16)
                + be32(height << 16))
        let mdhd = full("mdhd", be32(0) + be32(0) + be32(timescale) + be32(frames * frameDuration) + be16(0x55C4) + be16(0))
        let hdlr = full("hdlr", be32(0) + Array("vide".utf8) + zeros(12) + [0])
        let vmhd = box("vmhd", [0, 0, 0, 1] + zeros(8))
        let dinf = box("dinf", full("dref", be32(1) + box("url ", [0, 0, 0, 1])))
        let entry = box(
            "2vuy", zeros(6) + be16(1) + zeros(16) + be16(width) + be16(height) + be32(0x48_0000) + be32(0x48_0000) + be32(0) + be16(1)
                + zeros(32) + be16(24) + be16(0xFFFF))
        let stbl = box(
            "stbl",
            full("stsd", be32(1) + entry) + full("stts", be32(1) + be32(frames) + be32(frameDuration))
                + full("stsc", be32(1) + be32(1) + be32(frames) + be32(1)) + full("stsz", be32(frame.count) + be32(frames))
                + full("stco", be32(1) + be32(ftyp.count + 8)))
        let trak = box("trak", tkhd + box("mdia", mdhd + hdlr + box("minf", vmhd + dinf + stbl)))
        var located: [UInt8] = []
        let position = Array(iso6709.utf8)
        switch location {
        case .none:
            break
        case .quickTime:
            let keyNames = ["com.apple.quicktime.location.ISO6709", "com.apple.quicktime.location.name"].map { Array($0.utf8) }
            let keys = full("keys", be32(2) + keyNames.flatMap { be32($0.count + 8) + Array("mdta".utf8) + $0 })
            let items = box(
                "ilst", box(be32(1), box("data", be32(1) + be32(0) + position)) + box(be32(2), box("data", be32(1) + be32(0) + Array(place.utf8))))
            located =
                box("udta", box([0xA9, 0x78, 0x79, 0x7A], be16(position.count) + be16(0x15C7) + position))
                + box("meta", full("hdlr", be32(0) + Array("mdta".utf8) + zeros(12) + [0]) + keys + items)
        case .loci:
            let fixed = { (degrees: Double) in be32(Int((degrees * 65_536).rounded())) }
            located = box(
                "udta",
                full("loci", be16(0x15C7) + Array(place.utf8) + [0] + [0] + fixed(13.4092) + fixed(51.478) + fixed(432.1) + Array("earth".utf8) + [0, 0]))
        }
        return Data(ftyp + mdat + box("moov", mvhd + trak + located))
    }

    /// A mono 16-bit PCM WAVE file of `samples` silent samples at 8 kHz, with `extra` chunks after its data.
    static func wave(samples: UInt32 = 4_000, extra: [UInt8] = []) -> Data {
        let bytes = samples * 2
        let body =
            Array("WAVEfmt ".utf8) + le32(16) + [1, 0, 1, 0] + le32(8_000) + le32(16_000) + [2, 0, 16, 0] + Array("data".utf8) + le32(bytes)
            + [UInt8](repeating: 0, count: Int(bytes)) + extra
        return Data(Array("RIFF".utf8) + le32(UInt32(body.count)) + body)
    }

    /// A WAVE `LIST` chunk of INFO text, metadata the location check does not read.
    static let infoChunk: [UInt8] = Array("LIST".utf8) + le32(20) + Array("INFOICMT".utf8) + le32(8) + Array("a memo\0\0".utf8)

    /// An `.m4a` of `wave` with the planted position, written by AVFoundation's export (AAC), at `url`.
    static func recording(at url: URL, from wave: URL) async throws {
        let asset = AVURLAsset(url: wave)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw FixtureFailure.noExport
        }
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeUserDataLocationISO6709
        item.value = iso6709 as NSString
        session.metadata = [item]
        try await session.export(to: url, as: .m4a)
    }

    /// Every trace of the planted location in `data`, found by searching its bytes: the box names `©xyz` and `loci`,
    /// a location metadata key, the position's text and the place.
    static func traces(in data: Data) -> [String] {
        let patterns: [(String, [UInt8])] = [
            ("©xyz", [0xA9, 0x78, 0x79, 0x7A]), ("loci", Array("loci".utf8)), ("ISO6709 key", Array("ISO6709".utf8)),
            ("location key", Array("quicktime.location".utf8)), ("position", Array("+51.4780".utf8)), ("place", Array(place.utf8)),
        ]
        return patterns.filter { data.range(of: Data($0.1)) != nil }.map(\.0)
    }

    /// A box of `type` holding `content`.
    static func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
        box(Array(type.utf8), content)
    }

    /// A box of the four bytes `type` holding `content`.
    static func box(_ type: [UInt8], _ content: [UInt8]) -> [UInt8] {
        be32(content.count + 8) + type + content
    }

    /// A full box (version 0, no flags).
    static func full(_ type: String, _ content: [UInt8]) -> [UInt8] {
        box(type, [0, 0, 0, 0] + content)
    }

    /// Four big-endian bytes.
    static func be32(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Two big-endian bytes.
    static func be16(_ value: Int) -> [UInt8] {
        [8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Four little-endian bytes.
    static func le32(_ value: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
}

/// Why a fixture could not be made.
enum FixtureFailure: Error {
    /// AVFoundation offered no export session.
    case noExport
}
