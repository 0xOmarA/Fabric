internal import FabricAPI
internal import FabricCore
internal import FabricMedia
internal import FabricSync
internal import Foundation

/// What preparing a send costs before its upload can start (ES 1.5.7): the composer's preparation of a 5 MB photo, a
/// 200 MB video and a 1 GB plain file, from the user's file to staged ciphertext a send can carry, location check
/// included. The steps after it (the send command, the upload) are the same for every file and are not measured here.
package enum SendPreparationScenarios {
    /// Every send preparation scenario.
    package static func all() throws(BenchCatalogError) -> [any BenchScenario] {
        [
            try SendPreparation(name: "media.send.photo", kind: .photo), try SendPreparation(name: "media.send.video", kind: .video),
            try SendPreparation(name: "media.send.file", kind: .file),
        ]
    }
}

/// Prepares one file the way the composer's `MediaSends` does (the image core, then AVFoundation for video, then the
/// core's file branch) and deletes what it staged, each run.
package struct SendPreparation: BenchScenario {
    /// The scenario's name.
    package let name: ScenarioName
    /// No target: a figure to compare.
    package let budget: Budget? = nil
    /// Few runs: a run reads hundreds of megabytes.
    package let plan: MeasurementPlan
    /// What is sent.
    let kind: SentKind
    /// The scenario's folder.
    private let workspace = BenchWorkspace()
    /// The file sent, made by `prepare`.
    private let file = BenchSlot<URL>()
    /// The staging folder.
    private let staging = BenchSlot<AccountFolder>()

    /// What a scenario sends.
    enum SentKind {
        /// A 5 MB JPEG photo.
        case photo
        /// A 200 MB QuickTime video of uncompressed frames, carrying no location.
        case video
        /// A 1 GB plain file.
        case file
    }

    /// The scenario sending `kind`.
    init(name: String, kind: SentKind) throws(BenchCatalogError) {
        self.name = try ScenarioName.declared(name)
        self.kind = kind
        /* Fixed positive counts are always valid; the standard plan is only the type's required fallback. */
        plan = (try? MeasurementPlan(warmups: 1, measuredRuns: 5)) ?? .standard
    }

    /// Writes the file and creates the account folder.
    package func prepare() async throws(BenchFailure) {
        try workspace.create()
        let folder = try workspace.freshFolder()
        do {
            try FileManager.default.createDirectory(at: folder.appending(path: "account"), withIntermediateDirectories: true)
            let url: URL
            switch kind {
            case .photo:
                url = folder.appending(path: "photo.jpg")
                try Self.photo().write(to: url)
            case .video:
                url = folder.appending(path: "clip.mov")
                try Self.movie(bytes: 200_000_000).write(to: url)
            case .file:
                url = folder.appending(path: "archive.bin")
                FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil)
                let handle = try FileHandle(forWritingTo: url)
                let block = Data(repeating: 0x5A, count: 1 << 20)
                for _ in 0..<1_000 {
                    try handle.write(contentsOf: block)
                }
                try handle.close()
            }
            file.set(url)
            staging.set(AccountFolder(["staging"], in: folder.appending(path: "account")))
        } catch {
            throw .preparation(.inputUnavailable)
        }
    }

    /// Prepares the file as the composer does, then deletes everything staged.
    package func iterate() async throws(BenchFailure) {
        guard let url = file.get(), let staging = staging.get() else {
            throw .iteration(.inputUnavailable)
        }
        let attachments = AttachmentPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))
        let media = MediaPreparer(staging: staging, mediaConfig: .unknown(.notYetLoaded))
        do {
            if case .prepared = try await attachments.prepare(.file(url), name: url.lastPathComponent, budget: .interface) {
            } else if case .prepared = try await media.prepare(url, name: url.lastPathComponent) {
            } else {
                _ = try await attachments.prepareFile(.file(url), name: url.lastPathComponent)
            }
        } catch {
            throw .iteration(.unexpectedCount(expected: 1, actual: 0))
        }
        try? FileManager.default.removeItem(at: staging.url)
    }

    /// Deletes the scenario's folder.
    package func teardown() async {
        workspace.remove()
    }

    /// A JPEG of about 5 MB: a 4000 × 3000 picture of noise over gradients at the quality that lands nearest 5 MB.
    static func photo() throws -> Data {
        let width = 4_000
        let height = 3_000
        let stride = (width * 3 + 3) / 4 * 4
        var bytes = [UInt8](repeating: 0, count: 54 + stride * height)
        let header: [UInt8] =
            Array("BM".utf8) + littleEndian(54 + stride * height) + littleEndian(0) + littleEndian(54) + littleEndian(40) + littleEndian(width)
            + littleEndian(height) + [1, 0, 24, 0] + littleEndian(0) + littleEndian(stride * height) + littleEndian(2_835) + littleEndian(2_835)
            + littleEndian(0) + littleEndian(0)
        bytes.replaceSubrange(0..<54, with: header)
        var seed: UInt32 = 12_345
        for line in 0..<height {
            for column in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = UInt8(truncatingIfNeeded: seed >> 26)
                let at = 54 + line * stride + column * 3
                bytes[at] = UInt8(truncatingIfNeeded: column / 16) &+ noise
                bytes[at + 1] = UInt8(truncatingIfNeeded: line / 12) &+ noise
                bytes[at + 2] = UInt8(truncatingIfNeeded: (column + line) / 28) &+ noise
            }
        }
        var best = Data()
        for quality in [0.5, 0.6, 0.7, 0.8, 0.85, 0.9, 0.95] {
            let encoded = try ImageRewriter.jpeg(Data(bytes), quality: quality)
            if abs(encoded.count - 5_000_000) < abs(best.count - 5_000_000) {
                best = encoded
            }
        }
        return best
    }

    /// A QuickTime movie of about `bytes` bytes of uncompressed 640 × 480 frames, carrying no location.
    static func movie(bytes: Int) -> Data {
        let width = 640
        let height = 480
        let frame = [UInt8](repeating: 0x80, count: width * height * 2)
        let frames = max(bytes / frame.count, 1)
        let duration = 100
        func box(_ type: String, _ content: [UInt8]) -> [UInt8] {
            bigEndian(content.count + 8) + Array(type.utf8) + content
        }
        func full(_ type: String, _ content: [UInt8]) -> [UInt8] {
            box(type, [0, 0, 0, 0] + content)
        }
        let zeros = { (count: Int) in [UInt8](repeating: 0, count: count) }
        let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].flatMap(bigEndian)
        let ftyp = box("ftyp", Array("qt  ".utf8) + bigEndian(0) + Array("qt  ".utf8))
        let entry = box(
            "2vuy", zeros(6) + bigEndian16(1) + zeros(16) + bigEndian16(width) + bigEndian16(height) + bigEndian(0x48_0000) + bigEndian(0x48_0000)
                + bigEndian(0) + bigEndian16(1) + zeros(32) + bigEndian16(24) + bigEndian16(0xFFFF))
        let stbl = box(
            "stbl",
            full("stsd", bigEndian(1) + entry) + full("stts", bigEndian(1) + bigEndian(frames) + bigEndian(duration))
                + full("stsc", bigEndian(1) + bigEndian(1) + bigEndian(frames) + bigEndian(1)) + full("stsz", bigEndian(frame.count) + bigEndian(frames))
                + full("stco", bigEndian(1) + bigEndian(ftyp.count + 8)))
        let trak = box(
            "trak",
            full("tkhd", bigEndian(0) + bigEndian(0) + bigEndian(1) + bigEndian(0) + bigEndian(frames * duration) + zeros(16) + matrix
                + bigEndian(width << 16) + bigEndian(height << 16))
                + box(
                    "mdia",
                    full("mdhd", bigEndian(0) + bigEndian(0) + bigEndian(600) + bigEndian(frames * duration) + bigEndian16(0x55C4) + bigEndian16(0))
                        + full("hdlr", bigEndian(0) + Array("vide".utf8) + zeros(13))
                        + box("minf", box("vmhd", [0, 0, 0, 1] + zeros(8)) + box("dinf", full("dref", bigEndian(1) + box("url ", [0, 0, 0, 1]))) + stbl)))
        let mvhd = full(
            "mvhd", bigEndian(0) + bigEndian(0) + bigEndian(600) + bigEndian(frames * duration) + bigEndian(0x10000) + bigEndian16(0x100) + zeros(10)
                + matrix + zeros(24) + bigEndian(2))
        var data = Data(ftyp)
        data.append(contentsOf: bigEndian(frame.count * frames + 8) + Array("mdat".utf8))
        let block = Data(frame)
        for _ in 0..<frames {
            data.append(block)
        }
        data.append(contentsOf: box("moov", mvhd + trak))
        return data
    }

    /// Four big-endian bytes.
    static func bigEndian(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Two big-endian bytes.
    static func bigEndian16(_ value: Int) -> [UInt8] {
        [8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// Four little-endian bytes.
    static func littleEndian(_ value: Int) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
}
