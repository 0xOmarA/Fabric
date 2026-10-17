import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import Testing

/// When the process runtime reads a failed account set again (backbone 4.6, 5.2; C15, CR-W9-17).
struct AccountSetRetryTests {
    /// Transient registry failures in a row wait backbone 4.6's growing backoff (2 s, 4 s, 8 s at full jitter), and a
    /// read that succeeds resets the count, so the next failure waits 2 s again.
    @Test func transientReadFailuresBackOffAndASuccessResetsTheCount() {
        // Arrange
        var retry = AccountSetRetry()
        let reads: [AccountSetRead] = [
            .unreadable(.store(.busy)), .unreadable(.store(.io(code: 10))), .unreadable(.store(.busy)), .read([]),
            .unreadable(.store(.busy)),
        ]

        // Act
        let wakes = reads.map { retry.wake(after: $0, jitter: .none) }

        // Assert
        #expect(
            wakes == [
                .onChangeOrAfter(.seconds(2)), .onChangeOrAfter(.seconds(4)), .onChangeOrAfter(.seconds(8)), .onChange,
                .onChangeOrAfter(.seconds(2)),
            ])
    }

    /// The backoff stops growing at the `mustSucceed` cap of 300 s and never gives up.
    @Test func longFailingReadsWaitAtMostTheCap() {
        // Arrange
        var retry = AccountSetRetry()

        // Act
        let wakes = (0..<12).map { _ in retry.wake(after: .unreadable(.store(.busy)), jitter: .none) }

        // Assert
        #expect(wakes.suffix(4) == Array(repeating: .onChangeOrAfter(.seconds(300)), count: 4))
    }

    /// A failure no wait resolves schedules no timed read: a corrupt or newer registry (`salvageReadOnly`, storage
    /// fatal) and a local fault wait for the next change or safety pass.
    @Test func failuresNoWaitResolvesWaitForTheNextChange() {
        // Arrange
        var retry = AccountSetRetry()
        let reads: [AccountSetRead] = [
            .unreadable(.store(.corrupt)), .unreadable(.store(.schemaTooNew(.first))),
            .unreadable(.store(.constraint(ConstraintName(kind: .storeInvariant, detail: "registry")))),
        ]

        // Act
        let wakes = reads.map { retry.wake(after: $0, jitter: .none) }

        // Assert
        #expect(wakes == [.onChange, .onChange, .onChange])
    }
}
