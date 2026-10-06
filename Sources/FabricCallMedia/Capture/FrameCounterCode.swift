/// The picture that carries a frame counter through a real video codec (ES E7): Fabric's synthetic source
/// draws it, and the aiortc call peer (`Tests/Peers/calls/call_peer.py`, `FrameCode`) draws and reads the same
/// layout, so each side can prove which frames of the other arrived.
///
/// The frame is split into 8 columns and 6 horizontal bands. Bands 0 and 1 hold the counter's 16 bits, most
/// significant first, row by row; bands 2 and 3 hold their complements; bands 4 and 5 are grey. A set bit is a
/// white cell, a clear bit a black one. The cells are large (a sixth of the height, an eighth of the width), so
/// the picture survives lossy coding and scaling, and the complement rows reject a frame that decodes to noise.
/// Positions are fractions of the frame size, so a frame the sender's bandwidth adaptation scaled down still
/// reads.
///
/// ```swift
/// let cells = FrameCounterCode.cells(for: 513)
/// FrameCounterCode.reading(of: cells) == .counter(513)
/// ```
package enum FrameCounterCode {
    /// Cells per band.
    static let columns = 8
    /// Horizontal bands of the frame.
    static let bands = 6
    /// Bands holding bits (counter and complement).
    static let codedBands = 4
    /// Cells holding bits.
    static let cellCount = columns * codedBands
    /// The luma threshold between a black and a white cell.
    static let threshold = 128

    /// The 32 cell values for `counter`: its bits from the most significant down, then their complements.
    static func cells(for counter: UInt16) -> [Bool] {
        let bits = (0..<16).map { index in counter & (UInt16(1) << (15 - index)) != 0 }
        return bits + bits.map { !$0 }
    }

    /// The counter a frame's cells carry, or `unreadable` when the complement bands disagree with the counter.
    static func reading(of cells: [Bool]) -> FrameCounterReading {
        guard cells.count == cellCount else {
            return .unreadable
        }
        let bits = cells.prefix(16)
        let complement = cells.suffix(16)
        guard zip(bits, complement).allSatisfy({ $0 != $1 }) else {
            return .unreadable
        }
        let counter = bits.reduce(UInt16(0)) { value, bit in (value << 1) | (bit ? 1 : 0) }
        return .counter(counter)
    }

    /// The band of row `y` in a frame of `height` rows.
    static func band(ofRow y: Int, height: Int) -> Int {
        guard height > 0 else {
            return bands - 1
        }
        return min(bands - 1, y * bands / height)
    }

    /// The first and one-past-last column of pixels of cell column `column` in a frame of `width` pixels.
    static func columnSpan(_ column: Int, width: Int) -> PixelSpan {
        PixelSpan(start: column * width / columns, end: (column + 1) * width / columns)
    }

    /// The centre of cell `index` (row-major over the coded bands) in a frame of this size.
    static func centre(ofCell index: Int, width: Int, height: Int) -> PixelPoint {
        let column = index % columns
        let band = index / columns
        return PixelPoint(x: (2 * column + 1) * width / (2 * columns), y: (2 * band + 1) * height / (2 * bands))
    }
}

/// What a received frame's picture says.
package enum FrameCounterReading: Sendable, Hashable {
    /// The frame carries this counter.
    case counter(UInt16)
    /// The frame does not carry the counter picture (or arrived too damaged to read).
    case unreadable
}

/// A half-open run of pixel columns.
struct PixelSpan: Sendable, Equatable {
    /// The first column.
    let start: Int
    /// One past the last column.
    let end: Int
}

/// A pixel position.
struct PixelPoint: Sendable, Equatable {
    /// The column.
    let x: Int
    /// The row.
    let y: Int
}
