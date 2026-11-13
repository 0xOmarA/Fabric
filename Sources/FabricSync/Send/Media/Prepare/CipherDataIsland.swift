internal import CoreGraphics
internal import FabricAPI
internal import FabricCrypto
internal import Foundation

/// The BB 1.6 island of the attachment preparation core (AA 7.7, CR-W12-60): ImageIO reads staged ciphertext through a
/// `CGDataProvider` whose direct-access callback decrypts the requested range, and writes a GPS-free rewrite through a
/// `CGDataConsumer` whose callback encrypts into a new staged file, so location metadata is removed from ciphertext to
/// ciphertext and no plaintext reaches disk. Core Graphics offers both only as C callbacks over raw buffers, which is
/// why this file holds `unsafe`; nothing else in FabricSync does.
///
/// Safety: the info pointer is a box retained once when the provider or consumer is made and released once by its
/// release callback, and each callback reads or writes at most the `count` bytes Core Graphics hands it.
enum CipherDataIsland {
    /// A provider that reads `reader`'s plaintext by range, or `nil` when Core Graphics refuses one.
    static func provider(_ reader: AttachmentRangeReader) -> CGDataProvider? {
        let info = unsafe Unmanaged.passRetained(RangeReaderBox(reader)).toOpaque()
        var callbacks = unsafe CGDataProviderDirectCallbacks(
            version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                guard let info = unsafe info else {
                    return 0
                }
                let box = unsafe Unmanaged<RangeReaderBox>.fromOpaque(info).takeUnretainedValue()
                return unsafe box.copy(into: buffer, at: position, count: count)
            },
            releaseInfo: { info in
                guard let info = unsafe info else {
                    return
                }
                unsafe Unmanaged<RangeReaderBox>.fromOpaque(info).release()
            })
        return unsafe CGDataProvider(directInfo: info, size: off_t(reader.byteCount), callbacks: &callbacks)
    }

    /// A consumer that encrypts what it is given into `sink`, or `nil` when Core Graphics refuses one.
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

/// The reader a provider's callbacks reach through their info pointer.
private final class RangeReaderBox {
    /// The staged ciphertext, read as plaintext by range.
    let reader: AttachmentRangeReader

    /// A box around `reader`.
    init(_ reader: AttachmentRangeReader) {
        self.reader = reader
    }

    /// Copies up to `count` plaintext bytes from `position` into `buffer`, returning how many it copied (0 at the end or
    /// on a failed read, which ImageIO treats as the end of the data).
    func copy(into buffer: UnsafeMutableRawPointer, at position: off_t, count: Int) -> Int {
        let total = reader.byteCount
        guard position >= 0, position < off_t(total), count > 0 else {
            return 0
        }
        let start = Int(position)
        let end = count < total - start ? start + count : total
        guard let bytes = try? reader.plaintext(start..<end) else {
            return 0
        }
        return bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress else {
                return 0
            }
            unsafe buffer.copyMemory(from: base, byteCount: source.count)
            return source.count
        }
    }
}

/// Where an encrypting consumer writes: one staging stream, and the first failure it met, which the preparer reports
/// after ImageIO finished (a callback cannot throw).
final class EncryptingSink {
    /// The staged file being written.
    private(set) var stream: StagingStream
    /// The first write failure; every later write is refused.
    private(set) var failure: StagingFailure?

    /// A sink into `stream`.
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
