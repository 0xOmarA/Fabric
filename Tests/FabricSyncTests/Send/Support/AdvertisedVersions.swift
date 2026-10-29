import FabricAPI
import FabricCore
import FabricSync

/// The versions a test's server advertised, as the owner's stored facts would hold them: what `sync.membership` routes
/// a join's or knock's servers by (`JoinRouting`, N05).
struct AdvertisedVersions: SupportedVersionsReading {
    /// What the facts hold.
    let knowledge: Knowledge<SupportedVersions>

    /// Facts that never recorded `/versions`.
    static let unknown = AdvertisedVersions(knowledge: .unknown(.notYetLoaded))

    /// Facts recording a server that advertises `versions`.
    static func listing(_ versions: String...) -> AdvertisedVersions {
        AdvertisedVersions(knowledge: .known(SupportedVersions(versions: versions)))
    }

    /// The recorded knowledge.
    func supportedVersions() async -> Knowledge<SupportedVersions> {
        knowledge
    }
}
