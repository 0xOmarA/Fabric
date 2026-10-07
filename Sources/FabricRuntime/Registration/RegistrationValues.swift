package import FabricNotify
package import Foundation

/// The path of one copy of `Fabric.app`, symlinks resolved and standardised, as the registration stamp records it and
/// as the agent compares it (PN 1.2.3, 1.2.4): dormancy compares this path only, never the build.
package struct BundlePath: Sendable, Hashable {
    /// The path text.
    package let text: String

    /// The path of the bundle at `url`, symlinks resolved, so two spellings of one copy compare equal.
    package init(_ url: URL) {
        text = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    }

    /// A path as the stamp stored it.
    package init(stored text: String) {
        self.text = text
    }
}

/// The registration stamp `agent_registration(build_id, app_path)` (PN 1.2.3): the copy the app intends to run as the
/// agent. It never says that an agent was verified; verification reads `agent.sqlite` at every launch.
package struct RegistrationStamp: Sendable, Equatable {
    /// The build that wrote it.
    package let build: BuildStamp
    /// The bundle path of that build's copy.
    package let path: BundlePath

    /// A stamp from its parts.
    package init(build: BuildStamp, path: BundlePath) {
        self.build = build
        self.path = path
    }
}

/// The stamp as read.
package enum StampReading: Sendable, Equatable {
    /// No app has written a stamp in this root.
    case absent
    /// The stamp.
    case present(RegistrationStamp)
}

/// The background-delivery preference as read; a later build may write a code this build does not know.
package enum PreferenceReading: Sendable, Equatable {
    /// A preference this build knows (the default `on` when no row exists).
    case known(BackgroundDeliveryPreference)
    /// A code a newer build wrote. The agent treats it as not wanted, so an unknown choice never makes it sync.
    case unrecognized(Int64)
}

/// Whether any account this Mac could deliver for exists (PN 1.2.3 step 1, 1.2.4).
package enum AccountPresence: Sendable, Equatable {
    /// No account is `active` or `softLoggedOut` in the registry.
    case none
    /// At least one is.
    case some
}
