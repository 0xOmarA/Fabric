internal import CoreGraphics
internal import CoreVideo
internal import VideoToolbox
internal import WebRTC

/// The unsafe island of FabricCallMedia (backbone 1.6, ES E4): drawing the frame-counter picture into a new
/// `CVPixelBuffer`, and reading it back from the luma plane of a received frame.
///
/// `CVPixelBufferCreate` returns its buffer through an out-pointer and the pixels are reached through the base
/// address, so both directions need `unsafe`; nothing else in the module does. The layout itself (which cell
/// holds which bit, where a cell's centre is) is plain arithmetic in `FrameCounterCode`, outside the island.
/// Rows are written with one fill per cell, so a 320 × 240 frame costs a few hundred small fills.
///
/// ```swift
/// let buffer = try SyntheticFrameSource.pixelBuffer(counter: 7, size: .synthetic)
/// SyntheticFrameSource.reading(of: frame.buffer.toI420()) == .counter(7)
/// ```
///
/// Safety: writes stay inside the locked buffer this file created: rows are `bytesPerRow` apart and each fill ends
/// within the row's `width` × 4 bytes; reads touch only the 3 × 3 patches around the centres of the four coded bands'
/// cells, which the size guard (at least two pixels per cell, `strideY` at least the width) keeps inside the `strideY`
/// × `height` luma plane.
enum SyntheticFrameSource {
    /// The byte value of a white, black and grey BGRA channel.
    private static let white: UInt8 = 0xFF
    /// Black.
    private static let black: UInt8 = 0x00
    /// Grey, for the bands that carry no bits.
    private static let grey: UInt8 = 0x80
    /// Bytes per BGRA pixel.
    private static let bytesPerPixel = 4

    /// A BGRA frame of `size` showing `counter` in the frame-counter picture, the bands that carry no bits filled with
    /// `field`: grey, or white for the stand-in feed's bright shared window.
    static func pixelBuffer(counter: UInt16, size: FrameSize, field: SyntheticField = .grey) throws(SyntheticFrameFailure) -> CVPixelBuffer {
        var created: CVPixelBuffer?
        let status = unsafe CVPixelBufferCreate(
            kCFAllocatorDefault, size.width, size.height, kCVPixelFormatType_32BGRA, nil, &created)
        guard status == kCVReturnSuccess, let buffer = created else {
            throw .bufferUnavailable(status)
        }
        let locked = CVPixelBufferLockBaseAddress(buffer, [])
        guard locked == kCVReturnSuccess else {
            throw .bufferUnavailable(locked)
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = unsafe CVPixelBufferGetBaseAddress(buffer) else {
            throw .bufferUnavailable(kCVReturnInvalidPixelBufferAttributes)
        }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let cells = FrameCounterCode.cells(for: counter)
        for y in 0..<size.height {
            let row = unsafe base.advanced(by: y * stride)
            let band = FrameCounterCode.band(ofRow: y, height: size.height)
            guard band < FrameCounterCode.codedBands else {
                unsafe row.initializeMemory(as: UInt8.self, repeating: field == .bright ? white : grey, count: size.width * bytesPerPixel)
                continue
            }
            for column in 0..<FrameCounterCode.columns {
                let span = FrameCounterCode.columnSpan(column, width: size.width)
                let value = cells[band * FrameCounterCode.columns + column] ? white : black
                unsafe row.advanced(by: span.start * bytesPerPixel)
                    .initializeMemory(as: UInt8.self, repeating: value, count: (span.end - span.start) * bytesPerPixel)
            }
        }
        return buffer
    }

    /// The picture of `buffer` for the self view's layer, which draws pictures and not pixel buffers (A76); nil when
    /// VideoToolbox cannot make one. Its out-parameter is written through an address, so it lives on this island.
    static func picture(of buffer: CVPixelBuffer) -> CGImage? {
        var picture: CGImage?
        guard unsafe VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &picture) == noErr else {
            return nil
        }
        return picture
    }

    /// The counter shown by an I420 frame: the mean luma of a 3 × 3 patch at each cell's centre against the
    /// threshold, then the complement check of `FrameCounterCode`.
    static func reading(of buffer: any RTCI420BufferProtocol) -> FrameCounterReading {
        let width = Int(buffer.width)
        let height = Int(buffer.height)
        let stride = Int(buffer.strideY)
        guard width >= 2 * FrameCounterCode.columns, height >= 2 * FrameCounterCode.bands, stride >= width else {
            return .unreadable
        }
        let luma = unsafe buffer.dataY
        let cells = (0..<FrameCounterCode.cellCount).map { index in
            let centre = FrameCounterCode.centre(ofCell: index, width: width, height: height)
            var sum = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    sum += Int(unsafe luma[(centre.y + dy) * stride + centre.x + dx])
                }
            }
            return sum / 9 > FrameCounterCode.threshold
        }
        return FrameCounterCode.reading(of: cells)
    }
}

/// The size of generated frames.
struct FrameSize: Sendable, Equatable {
    /// Width in pixels.
    let width: Int
    /// Height in pixels.
    let height: Int

    /// The size of synthetic call video: small enough that WebRTC sends it at full resolution from the first
    /// frame on loopback.
    static let synthetic = FrameSize(width: 320, height: 240)
    /// The stand-in feed's shared window.
    static let sharedScreen = FrameSize(width: 960, height: 600)
}

/// Why a synthetic frame could not be made.
enum SyntheticFrameFailure: Error, Sendable, Equatable {
    /// Core Video refused to create or lock the buffer, with this status.
    case bufferUnavailable(CVReturn)
}

/// The field of a synthetic frame outside its coded bands.
enum SyntheticField {
    /// Mid grey: the frame counter's picture.
    case grey
    /// White: the stand-in feed's bright shared window.
    case bright
}
