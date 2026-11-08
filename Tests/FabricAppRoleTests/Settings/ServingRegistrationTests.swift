import FabricAppRole
import FabricNotify
import FabricRuntime
import Testing

/// Agent access 2.3: a serving agent delivers no notifications, so the notification pane (`AgentStatusBoard`'s facts)
/// and PN 1.10.1's `EffectiveNotificationState` read `serving` exactly as they read `notWanted`, for either reason and
/// either background-delivery preference; only the Agents pane reads the `serving` case itself.
@MainActor
struct ServingRegistrationTests {
    /// `serving(.noAccounts)` and `serving(.deliveryOff)` give the facts and the effective state `notWanted` gives.
    @Test(arguments: [BackgroundDeliveryPreference.on, .off])
    func servingRegistrationReadsLikeNotWantedForNotifications(background: BackgroundDeliveryPreference) {
        // Arrange
        let instance = AgentInstance(pid: 4242, build: BuildStamp(bytes: Array(repeating: 7, count: 16)))
        let states: [RegistrationState] = [.notWanted(.userTurnedOff), .serving(instance, .noAccounts), .serving(instance, .deliveryOff)]

        // Act
        let facts = states.map { state in
            let board = AgentStatusBoard(.reconciling)
            board.record(state)
            return board.agent(preference: background)
        }
        let effective = facts.map { fact in
            EffectiveNotificationState(
                inputs: NotificationStateInputs(
                    masterRule: .disabled, deviceDelivery: .on, accountHealth: .healthy, background: background, agent: fact.availability))
        }

        // Assert
        #expect(facts.allSatisfy { $0.availability == facts[0].availability })
        #expect(facts.allSatisfy { !$0.registering })
        #expect(facts[1].availability == .unavailable(.agentNotRunning(.noLiveAgent)))
        #expect(effective[1] == effective[0])
        #expect(effective[2] == effective[0])
    }
}
