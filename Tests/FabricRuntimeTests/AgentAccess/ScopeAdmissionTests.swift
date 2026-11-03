import FabricRuntime
import FabricTestScratchTesting
import FabricWork
import Testing

/// The admission table of agent access 4.2, which the catalog, the dispatcher, the gateway and the app's sheets read.
@Suite(.scratchDirectory)
struct ScopeAdmissionTests {
    /// Read Only admits `read` alone; Read and Send admits `read`, `converse`, `membership`, `profile` and
    /// `roomSettings` on the grant and `moderation`, `security` and `account` only with a Fabric step per operation.
    @Test func eachScopeAdmitsExactlyTheClassesOfTheTable() {
        // Arrange
        let classes = ActionClass.allCases

        // Act
        let readOnly = classes.map { ScopeAdmission.admission(of: $0, at: .read) }
        let readAndSend = classes.map { ScopeAdmission.admission(of: $0, at: .readAndSend) }

        // Assert
        #expect(classes == [.read, .converse, .membership, .profile, .roomSettings, .moderation, .security, .account])
        #expect(readOnly == [.admitted, .refused, .refused, .refused, .refused, .refused, .refused, .refused])
        #expect(
            readAndSend == [
                .admitted, .admitted, .admitted, .admitted, .admitted, .admittedWithFabricStep, .admittedWithFabricStep,
                .admittedWithFabricStep,
            ])
    }

    /// Only `converse`, `profile` and `roomSettings` take files; every class has a clause for the sheet's sentence; the
    /// lowest scope of `read` is Read Only and of every other class Read and Send; Read and Send includes Read.
    @Test func filesClausesAndScopeOrderFollowTheTable() {
        // Arrange
        let classes = ActionClass.allCases

        // Act
        let takingFiles = classes.filter { ScopeAdmission.row($0).files == .takesFiles }
        let lowest = classes.map { ScopeAdmission.lowestScope(admitting: $0) }

        // Assert
        #expect(takingFiles == [.converse, .profile, .roomSettings])
        #expect(classes.allSatisfy { !ScopeAdmission.row($0).clause.description.isEmpty })
        #expect(lowest == [.read] + Array(repeating: .readAndSend, count: 7))
        #expect(AccessScope.read < AccessScope.readAndSend)
    }
}
