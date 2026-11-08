package import FabricJSON

/// A rectangle in window points with its origin at the window's top-left corner, as the critic reads regions of a
/// render ("09, 340 to 936 x, 217 to 249 y", DESIGN.md 5.6) and as sidecars record every view's frame (5.4 step 6).
///
/// The harness keeps geometry in points, not pixels: the renders are 2x, but every token and reference measurement of
/// DESIGN.md 2.12 is in points.
package struct DesignRect: Sendable, Hashable {
    /// The leading edge, in points from the window's left edge.
    package let x: Double
    /// The top edge, in points from the window's top edge.
    package let y: Double
    /// The width in points.
    package let width: Double
    /// The height in points.
    package let height: Double

    /// A rectangle from its top-left corner and size, each rounded to hundredths of a point, the precision sidecars
    /// keep, so a rectangle read back from a sidecar equals the one written.
    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = DesignJSON.hundredths(x)
        self.y = DesignJSON.hundredths(y)
        self.width = DesignJSON.hundredths(width)
        self.height = DesignJSON.hundredths(height)
    }

    /// The bottom edge.
    package var maxY: Double { y + height }

    /// The trailing edge.
    package var maxX: Double { x + width }

    /// Whether the rectangle covers no area, so nothing it holds can be seen or sampled.
    package var isEmpty: Bool { width <= 0 || height <= 0 }

    /// Whether `other` lies wholly inside this rectangle, edges included.
    package func contains(_ other: DesignRect) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }

    /// The part of this rectangle inside `other`, or an empty rectangle at this origin when they do not meet.
    package func intersection(_ other: DesignRect) -> DesignRect {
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

/// A size in points: a window size of the render matrix (DESIGN.md 5.3) or a view's size.
package struct DesignSize: Sendable, Hashable {
    /// The width in points.
    package let width: Int
    /// The height in points.
    package let height: Int

    /// A size from its two sides.
    package init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// The size as render file names spell it, `1440x900`.
    package var token: String { "\(width)x\(height)" }

    /// The default window of set A and most other sets (DESIGN.md 5.3, revision 3): 1440 x 900 points.
    package static let standard = DesignSize(width: 1440, height: 900)
    /// The window of a set R pair whose Slack capture shows a whole window (DESIGN.md 5.3), until each pair takes its
    /// capture's own size.
    package static let capture = DesignSize(width: 1440, height: 900)
    /// The small window of set B: the minimum window (3.3.7's `minimumWindowIs760By480`).
    package static let small = DesignSize(width: 760, height: 480)
    /// The large window of set B.
    package static let large = DesignSize(width: 1680, height: 1050)
    /// Set B's windows (DESIGN.md 5.3): the minimum, either side of the 980 pt gutter threshold (2.9.12), either side of
    /// the 1100 pt list collapse with the right card open (3.3), the standard window and the large one.
    package static let setB: [DesignSize] = [
        .small, DesignSize(width: 979, height: 720), DesignSize(width: 980, height: 720), DesignSize(width: 1099, height: 800),
        DesignSize(width: 1100, height: 800), .standard, .large,
    ]
}

/// The JSON forms of the harness's numbers: sidecars and packets hold decimals (points, alpha, ratios), which
/// FabricJSON keeps as text.
package enum DesignJSON {
    /// `value` rounded to hundredths, the precision of every decimal the harness writes; a value that is not finite is
    /// kept, and `decimal(_:)` writes it as `null`.
    package static func hundredths(_ value: Double) -> Double {
        guard value.isFinite, abs(value) < 1e12 else {
            return value
        }
        let rounded = (value * 100).rounded() / 100
        return rounded == 0 ? 0 : rounded
    }

    /// `value` rounded to hundredths as a JSON number; a value that is not finite (which no frame, colour or ratio a
    /// render produces can be) becomes `null`, which `decimal(_:)` refuses on reading.
    package static func decimal(_ value: Double) -> JSONValue {
        guard value.isFinite else {
            return .null
        }
        let rounded = hundredths(value)
        guard let number = try? JSONNumber(rounded == 0 ? "0" : "\(rounded)") else {
            return .null
        }
        return .number(number)
    }

    /// The decimal held at `key` of `json`.
    package static func decimal(at key: JSONKey, of json: JSONView) throws(JSONDecodingError) -> Double {
        try json.member(key).number().double()
    }

    /// The decimal held at `key` of `json`, or `nil` when the member is absent.
    package static func decimalIfPresent(at key: JSONKey, of json: JSONView) throws(JSONDecodingError) -> Double? {
        guard let member = json[key], !member.isNull else {
            return nil
        }
        return try member.number().double()
    }

    /// The JSON object of `members`, dropping the optional ones that are absent.
    package static func object(_ members: [JSONObject.Member?]) -> JSONValue {
        .object(JSONObject(members: members.compactMap(\.self)))
    }

    /// One member of an object.
    package static func member(_ key: JSONKey, _ value: JSONValue) -> JSONObject.Member {
        JSONObject.Member(key: key, value: value)
    }

    /// One member of an object when `value` is present.
    package static func member(_ key: JSONKey, ifPresent value: JSONValue?) -> JSONObject.Member? {
        value.map { JSONObject.Member(key: key, value: $0) }
    }

    /// The case of `Value` whose raw value is the string at `key` of `json`; an unknown string fails under the rule
    /// `design.<key>`.
    package static func enumeration<Value: RawRepresentable>(
        _ type: Value.Type, at key: JSONKey, of json: JSONView
    ) throws(JSONDecodingError) -> Value where Value.RawValue == String {
        let text = try json.decode(String.self, at: key)
        guard let value = Value(rawValue: text) else {
            throw JSONDecodingError(path: [.key(key)], failure: .constraint(JSONConstraintViolation(rule: "design.\(key.rawValue)")))
        }
        return value
    }

    /// The JSON objects of the array at `key` of `json`, each decoded as `Element`.
    package static func array<Element: JSONDecodable>(_ type: Element.Type, at key: JSONKey, of json: JSONView) throws(JSONDecodingError) -> [Element] {
        try json.decode([Element].self, at: key)
    }

    /// The array of `values`, each encoded.
    package static func array<Element: JSONEncodable>(_ values: [Element]) -> JSONValue {
        .array(values.map { $0.jsonValue() })
    }
}

/// Window rectangles in JSON: `{"x":…,"y":…,"width":…,"height":…}` in points.
extension DesignRect: JSONCodable {
    /// Reads a rectangle.
    package init(json: JSONView) throws(JSONDecodingError) {
        x = try DesignJSON.decimal(at: "x", of: json)
        y = try DesignJSON.decimal(at: "y", of: json)
        width = try DesignJSON.decimal(at: "width", of: json)
        height = try DesignJSON.decimal(at: "height", of: json)
    }

    /// Writes the rectangle.
    package func jsonValue() -> JSONValue {
        ["x": DesignJSON.decimal(x), "y": DesignJSON.decimal(y), "width": DesignJSON.decimal(width), "height": DesignJSON.decimal(height)]
    }
}

/// Sizes in JSON: `{"width":…,"height":…}` in points.
extension DesignSize: JSONCodable {
    /// Reads a size.
    package init(json: JSONView) throws(JSONDecodingError) {
        width = try json.decode(Int.self, at: "width")
        height = try json.decode(Int.self, at: "height")
    }

    /// Writes the size.
    package func jsonValue() -> JSONValue {
        ["width": .number(JSONNumber(width)), "height": .number(JSONNumber(height))]
    }
}
