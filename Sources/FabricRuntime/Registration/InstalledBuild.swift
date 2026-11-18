package import FabricNotify

/// The build the running copy's bundle holds on disk now (PN 1.4): another build than the running one when the bundle
/// was replaced while this app stayed open (U-C-7).
package protocol InstalledBuildReading: Sendable {
    /// The build on disk now.
    func installed() -> InstalledBuild
}

/// What the bundle on disk holds.
package enum InstalledBuild: Sendable, Equatable {
    /// This build.
    case build(BuildStamp)
    /// It could not be read (no bundle, a replacement half done): nothing is concluded from it.
    case unreadable
}

/// A bundle that is never replaced: what processes outside an assembled bundle (tests) read.
package struct UnreplacedBundle: InstalledBuildReading {
    /// Nothing is concluded.
    package init() {}

    /// Unreadable, so the registrar goes on as for its own build.
    package func installed() -> InstalledBuild {
        .unreadable
    }
}
