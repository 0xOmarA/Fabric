import FabricCore
import Foundation
import Testing
import os

/// `SignpostSwitch`: `FABRIC_SIGNPOSTS=off` makes every signposter of `Signposts` `OSSignposter.disabled`, so a test run
/// writes no signpost to the unified log; unset or any other value leaves signposting as the shipping app has it.
@Suite
struct SignpostSwitchTests {
    /// Exactly `off` turns signposts off; unset, empty, another case or another word leaves them on.
    @Test func onlyOffTurnsSignpostsOff() {
        // Arrange
        let environments: [[String: String]] = [
            ["FABRIC_SIGNPOSTS": "off"], [:], ["FABRIC_SIGNPOSTS": "on"], ["FABRIC_SIGNPOSTS": "OFF"], ["FABRIC_SIGNPOSTS": ""],
            ["FABRIC_SIGNPOSTS": "0"], ["HOME": "/Users/someone"],
        ]

        // Act
        let switches = environments.map(SignpostSwitch.read)

        // Assert
        #expect(switches == [.off, .on, .on, .on, .on, .on, .on])
    }

    /// Off gives a disabled signposter for every category and for points of interest; on gives the signposter of the
    /// subsystem and category, enabled exactly when the system enables one made directly.
    @Test func offGivesDisabledSignpostersAndOnGivesTheCategorysOwn() {
        // Arrange
        let direct = OSSignposter(subsystem: BuildIdentity.bundleIdentifier, category: LogCategory.store.rawValue)
        let directVisible = OSSignposter(subsystem: BuildIdentity.bundleIdentifier, category: .pointsOfInterest)

        // Act
        let off = LogCategory.allCases.map { Signposts.make($0, switch: .off) }
        let offVisible = SignpostSwitch.off.signposter(subsystem: BuildIdentity.bundleIdentifier, category: .pointsOfInterest)
        let on = Signposts.make(.store, switch: .on)
        let onVisible = SignpostSwitch.on.signposter(subsystem: BuildIdentity.bundleIdentifier, category: .pointsOfInterest)

        // Assert
        #expect(off.allSatisfy { !$0.isEnabled })
        #expect(!offVisible.isEnabled)
        #expect(on.isEnabled == direct.isEnabled)
        #expect(onVisible.isEnabled == directVisible.isEnabled)
    }

    /// The facade's shared signposters follow this process's switch, read from its own environment: disabled when the
    /// run set `off` (the machine queue does), the category's own otherwise.
    @Test func sharedSignpostersFollowTheProcessSwitch() {
        // Arrange
        let expected = SignpostSwitch.read(ProcessInfo.processInfo.environment)
        let direct = OSSignposter(subsystem: BuildIdentity.bundleIdentifier, category: LogCategory.store.rawValue)

        // Act
        let shared = LogCategory.allCases.map(Signposts.signposter(for:))

        // Assert
        #expect(SignpostSwitch.process == expected)
        switch expected {
        case .off:
            #expect(shared.allSatisfy { !$0.isEnabled })
            #expect(!Signposts.pointsOfInterest.isEnabled)
        case .on:
            #expect(Signposts.store.isEnabled == direct.isEnabled)
        }
    }

    /// A set switch is passed on to a child alone; an unset one passes nothing.
    @Test func setSwitchIsPassedOnAlone() {
        // Arrange
        let off = ["FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"]
        let bare = ["HOME": "/Users/someone"]

        // Act
        let forwardedOff = SignpostSwitch.forwarded(from: off)
        let forwardedBare = SignpostSwitch.forwarded(from: bare)

        // Assert
        #expect(forwardedOff == ["FABRIC_SIGNPOSTS": "off"])
        #expect(forwardedBare.isEmpty)
    }

    /// A process started without the run's environment (the platform probe's agent) adopts the switch it took on from
    /// the run's files before its first signposter, and reads `off` although its own environment has no switch.
    @Test func adoptedEnvironmentBeforeTheFirstReadDecidesTheSwitch() {
        // Arrange
        let reading = SignpostSwitchReading { ["HOME": "/Users/someone"] }

        // Act
        let adopted = reading.adopt(["FABRIC_SIGNPOSTS": "off", "HOME": "/Users/someone"])
        let setting = reading.settle()

        // Assert
        #expect(adopted)
        #expect(setting == .off)
    }

    /// Without an adoption the reading falls back to the process environment.
    @Test func withoutAnAdoptionTheFallbackDecidesTheSwitch() {
        // Arrange
        let quiet = SignpostSwitchReading { ["FABRIC_SIGNPOSTS": "off"] }
        let bare = SignpostSwitchReading { [:] }

        // Act
        let settings = [quiet.settle(), bare.settle()]

        // Assert
        #expect(settings == [.off, .on])
    }

    /// Once read, the switch never changes: a late adoption is refused and the signposters already made keep agreeing
    /// with every later read.
    @Test func adoptionAfterTheFirstReadIsRefusedAndChangesNothing() {
        // Arrange
        let reading = SignpostSwitchReading { [:] }
        let first = reading.settle()

        // Act
        let adopted = reading.adopt(["FABRIC_SIGNPOSTS": "off"])
        let later = reading.settle()

        // Assert
        #expect(first == .on)
        #expect(!adopted)
        #expect(later == .on)
    }
}
