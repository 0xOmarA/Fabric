import FabricAppRole
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The app draws its text without macOS font smoothing, as Slack's desktop app does (`TextSmoothing`): it sets
/// `AppleFontSmoothing` 0 in the process's volatile argument domain, which is never written, and keeps the arguments
/// the process was started with.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TextSmoothingTests {
    /// Applying turns smoothing off in the argument domain and keeps what the domain already held (a launch argument).
    @Test func applyTurnsSmoothingOffInTheArgumentDomainAndKeepsTheArguments() throws {
        // Arrange
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "smoothing")))
        let before = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var withArgument = before
        withArgument["FabricSmoothingTestArgument"] = "kept"
        defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(withArgument, forName: UserDefaults.argumentDomain)
        defer {
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(before, forName: UserDefaults.argumentDomain)
        }

        // Act
        TextSmoothing.apply(to: defaults)
        let after = defaults.volatileDomain(forName: UserDefaults.argumentDomain)

        // Assert
        #expect(after[TextSmoothing.key] as? Int == 0)
        #expect(defaults.integer(forKey: TextSmoothing.key) == 0)
        #expect(defaults.object(forKey: TextSmoothing.key) != nil)
        #expect(after["FabricSmoothingTestArgument"] as? String == "kept")
    }
}
