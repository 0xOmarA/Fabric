import FabricAPI
import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricNet

/// How a response body is held while it arrives (backbone 2.1, 9.1; BB-A22, MEM-05), as exact counts: the bytes the
/// collector holds (`net.responseBody`) and the separate buffers holding them. An unlengthed body is kept as the chunks
/// URLSession delivered until it passes the spill threshold, then every later chunk goes straight to the file; a
/// download's body goes to its file as it arrives; and a delivery of several network regions reaches the collector as
/// those regions, never joined into one block. The footprint children these replace measured the same properties as
/// the growth of a whole process, which the allocator's mode decided.
@Suite(.scratchDirectory)
struct ResponseCollectorHoldingTests {
    /// The collector's held bytes.
    private static let held = CensusName("net.responseBody")
    /// The size of one delivered chunk.
    private static let chunk = 16 * 1_024
    /// The spill threshold of these tests.
    private static let threshold = 256 * 1_024

    /// 64 and 512 chunks of 16 KiB without `Content-Length`, against a 256 KiB threshold: the first 16 chunks are held
    /// as 16 buffers of 16 KiB, the seventeenth passes the threshold and the held chunks are written to the spill file,
    /// and the peak is the threshold plus one chunk for both bodies; the body completes as its 1 MiB or 8 MiB file with
    /// nothing held. A collector that grew one buffer would hold one block; one that never spilled would peak at the
    /// body's size.
    @Test func unlengthedBodyIsHeldAsItsChunksUntilItSpillsWhateverItsSize() throws {
        // Arrange
        let bodies = [64, 512]

        // Act
        let runs = try bodies.map { count in try Self.deliverUnlengthed(chunks: count) }

        // Assert
        let sixteenChunks = Array(repeating: Self.chunk, count: 16)
        let peak = HeldReading(current: 0, peak: Self.threshold + Self.chunk, imbalances: 0)
        #expect(runs.map(\.buffersAtThreshold) == [sixteenChunks, sixteenChunks])
        #expect(runs.map(\.buffersAfterSpill) == [[], []])
        #expect(runs.map(\.reading) == [peak, peak])
        #expect(runs.map(\.spilledBytes) == bodies.map { $0 * Self.chunk })
        #expect(runs.map(\.intact) == [true, true])
    }

    /// A download of 8 and of 64 chunks of 16 KiB with no length goes to its file chunk by chunk: no buffer is held
    /// between deliveries, each delivery is held only while it is written, so both peak at one chunk, the file holds
    /// every byte and no file stays open.
    @Test func downloadBodyGoesToItsFileAsItArrivesWhateverItsSize() throws {
        // Arrange
        let bodies = [8, 64]

        // Act
        let runs = try bodies.map { count in try Self.download(chunks: count) }

        // Assert
        let peak = HeldReading(current: 0, peak: Self.chunk, imbalances: 0)
        #expect(runs.map(\.buffersBetweenDeliveries) == [0, 0])
        #expect(runs.map(\.reading) == [peak, peak])
        #expect(runs.map(\.fileBytes) == bodies.map { $0 * Self.chunk })
        #expect(runs.map(\.openFiles) == [0, 0])
    }

    /// An upload of a 300 MB staged file goes to the wire as that file on the transfer session, never as bytes read into
    /// the request, and completes with the content URI it was created at.
    @Test func uploadStreamsItsStagedFileOnTheTransferSession() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let file = StagedFile(url: URL(filePath: "/staged/fabric-transfer-body.bin"), byteCount: 300_000_000)
        let endpoint = UploadContentToMXC(serverName: try ServerName("fabric.test"), mediaId: "large", file: file)
        let upload = fixture.call { () throws(NetworkFailure) in
            try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(endpoint), options: fixture.options()),
                progress: TransferID(owner: "intent-large", part: .original))
        }

        // Act
        let exchange = await fixture.transport.next()
        exchange.respond(status: 200, body: "{}")
        let receipt = await upload.value

        // Assert
        #expect(exchange.request.body == .file(file))
        #expect(exchange.request.session == .transfer)
        #expect((try? receipt.get())?.uri == (try MxcUri("mxc://fabric.test/large")))
    }

    /// Three deliveries of four 64 KiB network regions and a shorter last region each, sent to the session delegate as
    /// URLSession sends them (an `NSData` over the regions), are held as fifteen buffers of the regions' sizes, not as
    /// three blocks of the deliveries' sizes, and the body finishes with every byte in order.
    @Test func sessionDelegateHandsEachRegionOfADeliveryOnUnjoined() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "regions")
        let regions = try RegionFile(folder: folder)
        let lastRegions = [4_096, 8_192, 12_288]
        var deliveries: [NSData] = []
        for last in lastRegions {
            deliveries.append(try await regions.delivery(sizes: [65_536, 65_536, 65_536, 65_536, last]))
        }
        let observer = RecordingObserver()
        let plan = SpillPlan(threshold: 1 << 26, folder: AccountFolder(["spill"], in: folder), name: .sync)
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: try #require(URL(string: "https://example.org/_matrix/client/v3/sync")))
        let delegate = SessionDelegate()
        delegate.register(collector, for: task)
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        let receiver: AnyObject = delegate

        // Act
        for delivery in deliveries {
            receiver.deliver?(session, dataTask: task, didReceiveData: delivery)
        }
        let buffers = collector.heldBufferSizes
        collector.finished(error: nil)
        session.invalidateAndCancel()

        // Assert
        let expected = lastRegions.flatMap { [65_536, 65_536, 65_536, 65_536, $0] }
        let body: [UInt8]? =
            switch observer.completion {
            case .some(.response(let response)):
                switch response.body {
                case .memory(let bytes): bytes
                case .source: nil
                }
            case .some(.failed), .some(.cancelled), .none: nil
            }
        #expect(buffers == expected)
        #expect(observer.receivedBytes == expected.reduce(0, +))
        #expect(body == lastRegions.flatMap { regions.bytes(sizes: [65_536, 65_536, 65_536, 65_536, $0]) })
    }

    /// Delivers `chunks` chunks of 16 KiB, each filled with its index, without `Content-Length` to a collector spilling
    /// over the 256 KiB threshold, and reports what it held.
    private static func deliverUnlengthed(chunks count: Int) throws -> UnlengthedRun {
        let census = ResourceCensus.standalone()
        let plan = SpillPlan(threshold: threshold, folder: AccountFolder(["spill"], in: try TestScratch.newFolder(named: "account")), name: .sync)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan), meters: CollectorMeters(in: census))
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        var atThreshold: [Int] = []
        var afterSpill: [Int] = []
        for index in 0..<count {
            collector.received(data: Data(repeating: UInt8(truncatingIfNeeded: index), count: chunk))
            switch index {
            case 15: atThreshold = collector.heldBufferSizes
            case 16: afterSpill = collector.heldBufferSizes
            default: break
            }
        }
        collector.finished(error: nil)
        let spilled: [UInt8]
        switch observer.completion {
        case .some(.response(let response)):
            switch response.body {
            case .source(let source): spilled = try source.read(0..<source.byteCount)
            case .memory: spilled = []
            }
        case .some(.failed), .some(.cancelled), .none:
            spilled = []
        }
        let intact = spilled == (0..<count).flatMap { Array(repeating: UInt8(truncatingIfNeeded: $0), count: chunk) }
        return UnlengthedRun(
            buffersAtThreshold: atThreshold, buffersAfterSpill: afterSpill, reading: census.heldBytes(held).reading,
            spilledBytes: spilled.count, intact: intact)
    }

    /// Downloads `chunks` chunks of 16 KiB with a 200 and no length into a file, and reports what the collector held.
    private static func download(chunks count: Int) throws -> DownloadRun {
        let census = ResourceCensus.standalone()
        let file = try TestScratch.newFolder(named: "download").appending(path: "media.bin")
        let plan = FileBodyPlan(url: file, start: .wholeBody, head: ResponseHeadRecord())
        let collector = ResponseCollector(observer: RecordingObserver(), destination: .file(plan), meters: CollectorMeters(in: census))
        collector.received(head: try CollectorWorkload.response(fields: [:]))
        var buffers = 0
        for index in 0..<count {
            collector.received(data: Data(repeating: UInt8(truncatingIfNeeded: index), count: chunk))
            buffers += collector.heldBufferSizes.count
        }
        collector.finished(error: nil)
        let size = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int
        return DownloadRun(
            buffersBetweenDeliveries: buffers, reading: census.heldBytes(held).reading, fileBytes: size ?? 0,
            openFiles: census.snapshot()[.live(CensusName("files.open"))])
    }
}

/// What an unlengthed body left the collector holding.
private struct UnlengthedRun {
    /// The buffers held after the sixteenth chunk, at the threshold.
    let buffersAtThreshold: [Int]
    /// The buffers held after the seventeenth chunk passed it.
    let buffersAfterSpill: [Int]
    /// The held bytes at the end.
    let reading: HeldReading
    /// The bytes of the completed spill file.
    let spilledBytes: Int
    /// Whether the file holds the chunks in order.
    let intact: Bool
}

/// What a download left the collector holding.
private struct DownloadRun {
    /// The buffers held after each delivery, summed.
    let buffersBetweenDeliveries: Int
    /// The held bytes at the end.
    let reading: HeldReading
    /// The size of the downloaded file.
    let fileBytes: Int
    /// The body files still open.
    let openFiles: Int
}

/// A file of known bytes whose prefixes dispatch I/O reads back as dispatch data objects, one buffer each, so a test
/// can join several into the discontiguous `NSData` URLSession delivers.
private struct RegionFile {
    /// The file.
    private let url: URL
    /// The bytes it holds.
    private let content: [UInt8]

    /// Writes 64 KiB of known bytes into `folder`.
    init(folder: URL) throws {
        url = folder.appending(path: "regions.bin")
        content = (0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 8) }
        try Data(content).write(to: url)
    }

    /// The bytes of a delivery of regions of `sizes`: each the file's first bytes.
    func bytes(sizes: [Int]) -> [UInt8] {
        sizes.flatMap { content.prefix($0) }
    }

    /// One delivery: a dispatch data object of one region per size, each read from the file's start by dispatch I/O.
    func delivery(sizes: [Int]) async throws -> NSData {
        var delivery = DispatchData.empty
        for size in sizes {
            delivery.append(try await region(bytes: size))
        }
        guard let data = (delivery as AnyObject) as? NSData else {
            throw RegionFileError.notData
        }
        return data
    }

    /// The first `bytes` bytes of the file as a dispatch data object of its own buffer.
    private func region(bytes: Int) async throws -> DispatchData {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let descriptor = handle.fileDescriptor
        let read = await withCheckedContinuation { (continuation: CheckedContinuation<RegionRead, Never>) in
            DispatchIO.read(fromFileDescriptor: descriptor, maxLength: bytes, runningHandlerOn: .global()) { data, error in
                continuation.resume(returning: RegionRead(data: data, error: error))
            }
        }
        guard read.error == 0, read.data.count == bytes else {
            throw RegionFileError.shortRead
        }
        return read.data
    }
}

/// The Objective-C entry point URLSession calls with body bytes, declared so a test can send that message to the
/// session delegate the way URLSession does (an `NSData`, which Swift does not bridge on this path).
@objc private protocol BodyDeliveryMessage {
    /// `-URLSession:dataTask:didReceiveData:`.
    @objc(URLSession:dataTask:didReceiveData:)
    func deliver(_ session: URLSession, dataTask: URLSessionDataTask, didReceiveData data: NSData)
}

/// What one dispatch I/O read returned.
private struct RegionRead: Sendable {
    /// The bytes read.
    let data: DispatchData
    /// The POSIX error, 0 for none.
    let error: Int32
}

/// Why a delivery could not be made.
private enum RegionFileError: Error {
    /// A dispatch data object did not bridge to `NSData`.
    case notData
    /// Dispatch I/O read fewer bytes than asked.
    case shortRead
}
