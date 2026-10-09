import FabricAPI
import FabricCore
import FabricJSON
@testable import FabricNet
import Foundation

/// Body deliveries shaped like URLSession's at loopback speed, handed to the transport's session delegate through the
/// Objective-C selector URLSession calls, for the delegate's footprint bound (backbone 2.1, 9.1; BB-A22).
///
/// Each delivery is a dispatch data object of 256 KiB regions (the network buffers URLSession read since the last
/// callback) and between 2 and 3.5 MiB in all, a different size each time. A delegate that bridged a delivery to
/// `Data` copied it into one block of that size, a block the allocator keeps after it is freed when it is larger than
/// 2 MiB and of a size not seen before; a delegate that writes the regions allocates nothing per delivery. An
/// exit-test child runs the deliveries and prints a `DeliveryFootprintReport` behind `reportMarker`, so the footprint
/// it reads is that of a process doing nothing else.
enum DeliveryWorkload {
    /// The deliveries.
    static let deliveries = 24
    /// The size of one region, as Network.framework reads it.
    static let regionBytes = 256 * 1_024
    /// The full regions of every delivery; each also gets a shorter last region of its own size.
    static let fullRegions = 8
    /// The step between the last regions of consecutive deliveries.
    static let lastRegionStep = 64 * 1_024
    /// The prefix of the stdout line that carries the child's report.
    static let reportMarker = "delivery-footprint-report="

    /// The size of delivery `index`: its full regions and a last region of `index + 1` steps.
    static func deliveryBytes(_ index: Int) -> Int {
        fullRegions * regionBytes + (index + 1) * lastRegionStep
    }

    /// The bytes of every delivery together.
    static var bodyBytes: Int {
        (0..<deliveries).reduce(0) { $0 + deliveryBytes($1) }
    }

    /// Delivers the body through a session delegate to a collector spilling under `folder` and reports the footprint
    /// growth.
    static func deliver(folder: String) async throws -> DeliveryFootprintReport {
        let root = URL(filePath: folder)
        let source = root.appending(path: "regions.bin")
        try Data(repeating: UInt8(ascii: "a"), count: max(regionBytes, deliveries * lastRegionStep)).write(to: source)
        let reader = try FileHandle(forReadingFrom: source)
        let plan = SpillPlan(
            threshold: SpillLocation.threshold, partial: root.appending(path: "sync.json.partial"), complete: root.appending(path: "sync.json"))
        guard let url = URL(string: "https://example.org/_matrix/client/v3/sync") else {
            throw DeliveryWorkloadError.badURL
        }
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: url)
        let observer = RecordingObserver()
        let collector = ResponseCollector(observer: observer, destination: .spill(plan))
        let delegate = SessionDelegate()
        delegate.register(collector, for: task)
        collector.received(head: try CollectorWorkload.response(fields: ["Content-Length": String(bodyBytes)]))
        let probe = NetChildFootprint()
        let baseline = try probe.current()
        let receiver: AnyObject = delegate
        for index in 0..<deliveries {
            var delivery = DispatchData.empty
            for _ in 0..<fullRegions {
                delivery.append(try await region(of: reader, bytes: regionBytes))
            }
            delivery.append(try await region(of: reader, bytes: (index + 1) * lastRegionStep))
            guard let bytes = (delivery as AnyObject) as? NSData else {
                throw DeliveryWorkloadError.notData
            }
            receiver.deliver?(session, dataTask: task, didReceiveData: bytes)
        }
        let after = try probe.current()
        task.cancel()
        session.invalidateAndCancel()
        try reader.close()
        let spilled = (try? FileManager.default.attributesOfItem(atPath: plan.partial.path(percentEncoded: false))[.size] as? Int) ?? 0
        return DeliveryFootprintReport(spilledBytes: spilled, baseline: baseline, after: after)
    }

    /// One region of `bytes` bytes read from the start of `reader` by dispatch I/O, which hands it over as a dispatch
    /// data object of its own buffer.
    private static func region(of reader: FileHandle, bytes: Int) async throws -> DispatchData {
        try reader.seek(toOffset: 0)
        let descriptor = reader.fileDescriptor
        let read = await withCheckedContinuation { (continuation: CheckedContinuation<RegionRead, Never>) in
            DispatchIO.read(fromFileDescriptor: descriptor, maxLength: bytes, runningHandlerOn: .global()) { data, error in
                continuation.resume(returning: RegionRead(data: data, error: error))
            }
        }
        guard read.error == 0, read.data.count == bytes else {
            throw DeliveryWorkloadError.shortRead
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

/// What the child saw: the bytes in the spill file and the footprint around the deliveries.
struct DeliveryFootprintReport: Codable, Sendable {
    /// The size of the partial spill file after the last delivery.
    let spilledBytes: Int
    /// The footprint before the first delivery.
    let baseline: UInt64
    /// The footprint after the last one.
    let after: UInt64

    /// How far the deliveries raised the footprint; zero when it only fell.
    var growth: UInt64 { after - min(after, baseline) }
}

/// Why the workload could not run.
enum DeliveryWorkloadError: Error {
    /// The request URL did not parse.
    case badURL
    /// A dispatch data object did not bridge to `NSData`.
    case notData
    /// Dispatch I/O read fewer bytes than asked.
    case shortRead
}
