internal import CoreGraphics
internal import FabricAPI
internal import Foundation

/// Each ImageIO consumer holds one retain on its encrypting sink until the release callback.
/// The write callback reads at most the number of bytes Core Graphics provides.
enum CipherDataIsland {
    static func consumer(_ sink: EncryptingSink) -> CGDataConsumer? {
        let info = unsafe Unmanaged.passRetained(sink).toOpaque()
        var callbacks = unsafe CGDataConsumerCallbacks(
            putBytes: { info, buffer, count in
                guard let info = unsafe info else {
                    return 0
                }
                let sink = unsafe Unmanaged<EncryptingSink>.fromOpaque(info).takeUnretainedValue()
                return unsafe sink.put(buffer, count: count)
            },
            releaseConsumer: { info in
                guard let info = unsafe info else {
                    return
                }
                unsafe Unmanaged<EncryptingSink>.fromOpaque(info).release()
            })
        return unsafe CGDataConsumer(info: info, cbks: &callbacks)
    }
}

/// Where an encrypting consumer writes: one staging stream, and the first failure it met, which the preparer reports
/// after ImageIO finished (a callback cannot throw).
final class EncryptingSink {
    /// The staged file being written.
    private(set) var stream: StagingStream
    /// The first write failure; every later write is refused.
    private(set) var failure: StagingFailure?

    init(_ stream: StagingStream) {
        self.stream = stream
    }

    /// Encrypts `count` bytes at `buffer` into the stream, returning how many it took (0 after a failure, which makes
    /// ImageIO fail the destination).
    fileprivate func put(_ buffer: UnsafeRawPointer, count: Int) -> Int {
        guard failure == nil, count > 0 else {
            return 0
        }
        let bytes = unsafe Array(UnsafeRawBufferPointer(start: buffer, count: count))
        do {
            try stream.write(bytes)
        } catch {
            failure = error
            return 0
        }
        return count
    }
}
