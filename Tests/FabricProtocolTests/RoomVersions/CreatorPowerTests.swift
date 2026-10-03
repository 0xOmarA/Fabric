import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Creator privilege per room version (spec v12 "room creators", MSC4289; DC 9.7, PN 1.6.2).
struct CreatorPowerTests {
    /// In version 12 the create event's sender and every `additional_creators` entry have a power above every
    /// integer, including the largest canonical level another user can hold.
    @Test func v12CreatorsAboveEveryInteger() throws {
        // Arrange
        let rules = KnownRoomVersion.v12.rules
        let alice = try UserId("@alice:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let bob = try UserId("@bob:fabric.test")
        let dave = try UserId("@dave:fabric.test")
        let createContent = try JSONFixture.view(#"{"room_version":"12","additional_creators":["@carol:fabric.test"]}"#)
        let levelsContent = try JSONFixture.view(#"{"users":{"@bob:fabric.test":9007199254740991},"users_default":0}"#)

        // Act
        let creators = try rules.creators(createSender: alice, content: createContent)
        let levels = try rules.powerLevels(from: levelsContent, creators: creators)
        let powers = [alice, carol, bob, dave].map { levels.effectivePower(of: $0, creators: creators) }

        // Assert
        #expect(creators.users == [alice, carol])
        #expect(powers == [.creator, .creator, .level(9_007_199_254_740_991), .level(0)])
        #expect(powers[0] > powers[2])
        #expect(powers[1] > .level(Int64.max))
        #expect(powers[0].satisfies(9_007_199_254_740_991))
        #expect(!powers[2].satisfies(9_007_199_254_740_991 + 1))
    }

    /// Version 12 power levels that list a creator in `users` are refused (auth rule 10.4), so a creator can
    /// never appear demoted.
    @Test func v12PowerLevelsListingACreatorAreRefused() throws {
        // Arrange
        let rules = KnownRoomVersion.v12.rules
        let creators = try rules.creators(
            createSender: try UserId("@alice:fabric.test"), content: try JSONFixture.view(#"{"additional_creators":["@carol:fabric.test"]}"#))
        let content = try JSONFixture.view(#"{"users":{"@carol:fabric.test":0}}"#)

        // Act
        let error = #expect(throws: PowerLevelsError.self) { try rules.powerLevels(from: content, creators: creators) }

        // Assert
        #expect(error == .creatorListed(try UserId("@carol:fabric.test")))
    }

    /// Version 12 refuses `additional_creators` that is not an array of user IDs.
    @Test func v12AdditionalCreatorsThatAreNotUserIdsAreRefused() throws {
        // Arrange
        let rules = KnownRoomVersion.v12.rules
        let sender = try UserId("@alice:fabric.test")
        let notArray = try JSONFixture.view(#"{"additional_creators":"@carol:fabric.test"}"#)
        let badElement = try JSONFixture.view(#"{"additional_creators":["@carol:fabric.test","carol"]}"#)

        // Act
        let notArrayError = #expect(throws: CreateContentError.self) { try rules.creators(createSender: sender, content: notArray) }
        let badElementError = #expect(throws: CreateContentError.self) { try rules.creators(createSender: sender, content: badElement) }

        // Assert
        #expect(notArrayError == .additionalCreatorsNotAnArray)
        #expect(badElementError == .invalidAdditionalCreator(index: 1))
    }

    /// Before version 12 the creator is an ordinary user once power levels exist, `additional_creators` means
    /// nothing, and listing the creator is allowed.
    @Test func v11CreatorIsAnOrdinaryUserOncePowerLevelsExist() throws {
        // Arrange
        let rules = KnownRoomVersion.v11.rules
        let alice = try UserId("@alice:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let creators = try rules.creators(createSender: alice, content: try JSONFixture.view(#"{"additional_creators":["@carol:fabric.test"]}"#))
        let content = try JSONFixture.view(#"{"users":{"@alice:fabric.test":0},"users_default":5}"#)

        // Act
        let levels = try rules.powerLevels(from: content, creators: creators)
        let powers = [alice, carol].map { levels.effectivePower(of: $0, creators: creators) }

        // Assert
        #expect(creators.users == [alice])
        #expect(creators.privilege == .powerLevelsOnly)
        #expect(powers == [.level(0), .level(5)])
    }

    /// Without a power levels event the version 1 to 11 creator has 100 and everyone else 0, while a version
    /// 12 creator stays above every integer.
    @Test func roomWithoutPowerLevelsGivesTheCreatorItsVersionsPower() throws {
        // Arrange
        let alice = try UserId("@alice:fabric.test")
        let bob = try UserId("@bob:fabric.test")
        let empty = try JSONFixture.view("{}")
        let v11 = KnownRoomVersion.v11.rules
        let v12 = KnownRoomVersion.v12.rules

        // Act
        let v11Creators = try v11.creators(createSender: alice, content: empty)
        let v12Creators = try v12.creators(createSender: alice, content: empty)
        let v11Powers = [alice, bob].map { v11.powerLevelsWithoutEvent().effectivePower(of: $0, creators: v11Creators) }
        let v12Powers = [alice, bob].map { v12.powerLevelsWithoutEvent().effectivePower(of: $0, creators: v12Creators) }

        // Assert
        #expect(v11Powers == [.level(100), .level(0)])
        #expect(v12Powers == [.creator, .level(0)])
        #expect(v11.powerLevelsWithoutEvent().source == .noEvent)
    }
}
