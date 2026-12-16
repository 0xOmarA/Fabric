struct DesignRect: Sendable, Hashable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = hundredths(x)
        self.y = hundredths(y)
        self.width = hundredths(width)
        self.height = hundredths(height)
    }

    var maxY: Double { y + height }

    var maxX: Double { x + width }

    var isEmpty: Bool { width <= 0 || height <= 0 }

    func contains(_ other: DesignRect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }

    func intersection(_ other: DesignRect) -> DesignRect {
        let left = Swift.max(x, other.x)
        let top = Swift.max(y, other.y)
        let right = Swift.min(maxX, other.maxX)
        let bottom = Swift.min(maxY, other.maxY)
        guard right > left, bottom > top else {
            return DesignRect(x: x, y: y, width: 0, height: 0)
        }
        return DesignRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

struct DesignSize: Sendable, Hashable {
    let width: Int
    let height: Int

    var token: String { "\(width)x\(height)" }

    static let standard = DesignSize(width: 1440, height: 900)
    static let small = DesignSize(width: 760, height: 480)
    static let large = DesignSize(width: 1680, height: 1050)
    /// Exercise both sides of the 980 pt gutter and 1100 pt sidebar thresholds.
    static let setB: [DesignSize] = [
        .small, DesignSize(width: 979, height: 720), DesignSize(width: 980, height: 720), DesignSize(width: 1099, height: 800),
        DesignSize(width: 1100, height: 800), .standard, .large,
    ]
}

/// Round subpixel measurements consistently before comparing samples.
func hundredths(_ value: Double) -> Double {
    (value * 100).rounded() / 100
}
