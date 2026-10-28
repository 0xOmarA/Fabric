import FabricTestHarness
import Testing

/// The proxy profiles every W12.5 system test runs under (PLAN W12.5: W13.1 does not cover this package).
enum SalvageProfile: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// No profile.
    case plain
    /// `spec-minimum`: every optional field the spec lets a server omit is omitted.
    case specMinimum
    /// `hostile`: duplicated events, rooms in two sections, far-future timestamps, malformed items.
    case hostile

    /// The profiles of the variant.
    var profiles: [ProxyProfile] {
        switch self {
        case .plain: []
        case .specMinimum: [.specMinimum]
        case .hostile: [.hostile]
        }
    }

    /// The variant's name in test output.
    var testDescription: String {
        rawValue
    }
}
