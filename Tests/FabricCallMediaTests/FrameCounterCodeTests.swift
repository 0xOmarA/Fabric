@testable import FabricCallMedia
import Testing

/// The frame-counter picture's bit layout, which the aiortc call peer reads and draws with the same rules.
@Suite struct FrameCounterCodeTests {
    /// Every counter written into cells reads back as itself.
    @Test(arguments: [UInt16(0), 1, 2, 255, 256, 4097, 43_690, 65_535])
    func cellsOfACounterReadBackAsThatCounter(counter: UInt16) {
        // Arrange
        let cells = FrameCounterCode.cells(for: counter)

        // Act
        let reading = FrameCounterCode.reading(of: cells)

        // Assert
        #expect(cells.count == 32)
        #expect(reading == .counter(counter))
    }

    /// A picture whose complement band disagrees with the counter band (noise, a frame of another source) is
    /// unreadable rather than a wrong counter.
    @Test func cellsWithAFlippedComplementAreUnreadable() {
        // Arrange
        var cells = FrameCounterCode.cells(for: 513)
        cells[20].toggle()

        // Act
        let reading = FrameCounterCode.reading(of: cells)

        // Assert
        #expect(reading == .unreadable)
    }

    /// An all-black frame (every cell clear) fails the complement check.
    @Test func blackFrameIsUnreadable() {
        // Arrange
        let cells = Array(repeating: false, count: 32)

        // Act
        let reading = FrameCounterCode.reading(of: cells)

        // Assert
        #expect(reading == .unreadable)
    }

    /// Cell centres sit inside the four coded bands and the eight columns, scaled to the frame size.
    @Test func cellCentresScaleWithTheFrame() {
        // Arrange
        let sizes = [FrameSize(width: 320, height: 240), FrameSize(width: 160, height: 120)]

        // Act
        let centres = sizes.map { size in
            [0, 7, 8, 31].map { FrameCounterCode.centre(ofCell: $0, width: size.width, height: size.height) }
        }

        // Assert
        #expect(centres[0] == [PixelPoint(x: 20, y: 20), PixelPoint(x: 300, y: 20), PixelPoint(x: 20, y: 60), PixelPoint(x: 300, y: 140)])
        #expect(centres[1] == [PixelPoint(x: 10, y: 10), PixelPoint(x: 150, y: 10), PixelPoint(x: 10, y: 30), PixelPoint(x: 150, y: 70)])
    }
}
