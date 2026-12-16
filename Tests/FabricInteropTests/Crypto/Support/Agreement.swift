/// One input decided by Fabric and by vodozemac.
struct AgreementCase: Sendable {
    /// What the input is.
    let label: String
    /// Fabric's decision.
    let fabric: Decision
    /// vodozemac's decision.
    let vodozemac: Decision

    /// Whether both decided the same way, payload included.
    var agrees: Bool { fabric == vodozemac }

    /// A failure line naming the input and both decisions.
    var mismatch: String { "\(label): Fabric \(fabric), vodozemac \(vodozemac)" }
}

/// Hexadecimal helpers for vectors written as the papers print them.
enum Hex {
    /// The bytes of a hexadecimal string; other characters are ignored.
    static func bytes(_ text: String) -> [UInt8] {
        let digits = text.compactMap { $0.hexDigitValue }
        return stride(from: 0, to: digits.count - 1, by: 2).map { UInt8(digits[$0] * 16 + digits[$0 + 1]) }
    }
}

extension Decision {
    /// The decision without its payload (for operations that produce none, such as parsing a key).
    var withoutPayload: Decision {
        switch self {
        case .accepted: .accepted([])
        case .refused: .refused
        }
    }
}
