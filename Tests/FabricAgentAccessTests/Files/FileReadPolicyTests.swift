@testable import FabricAgentAccess
import FabricMCP
import FabricTestScratchTesting
import FabricWork
import Testing

/// AA-T26 `fileReadPolicyJudgesTheResolvedPath` (agent access 7.7): the refused locations over resolved paths, compared
/// after case folding and NFD normalisation, and the file step's digest over the file's identity.
@Suite(.scratchDirectory)
struct FileReadPolicyTests {
    /// The policy of alice, whose data root is Fabric's under her Library, on a boot volume group of devices 1 and 2.
    private static let policy = FileReadPolicy(home: "/Users/alice", dataRoot: "/Users/alice/Fabric Data", bootDevices: [1, 2])

    /// Hidden components anywhere, `~/Library`, Fabric's data root and paths outside the home folder and `/Volumes` are
    /// refused with their rule.
    @Test(arguments: [
        ["/Users/alice/.ssh/id_ed25519", "hidden"], ["/Users/alice/Projects/app/.git/config", "hidden"], ["/Users/alice/.claude/.credentials.json", "hidden"],
        ["/Volumes/.timemachine/x", "hidden"], ["/Users/alice/Library/Messages/chat.db", "library"], ["/Users/alice/Fabric Data/registry.sqlite", "fabricData"],
        ["/etc/passwd", "outsideHome"], ["/Users/bob/Documents/a.txt", "outsideHome"], ["/private/var/db/x", "outsideHome"],
    ])
    func refusedLocationsNameTheirRule(path: [String]) {
        // Arrange
        let resolved = path[0]

        // Act
        let verdict = Self.policy.verdict(resolvedPath: resolved, device: 1)

        // Assert
        #expect(verdict == .refused(FileLocationRule(rawValue: path[1])!))
    }

    /// A path that climbs with `..` is refused, wherever it climbs to: `~/Documents/../Library/x` names `~/Library` and
    /// must never pass as under `~/Documents`, whether or not the bridge's resolution removed the `..` first.
    @Test(arguments: ["/Users/alice/Documents/../Library/Messages/chat.db", "/Users/alice/Documents/../Documents/a.txt", "/Users/alice/../bob/a.txt"])
    func aPathThatClimbsWithDotDotIsRefused(path: String) {
        // Arrange
        let resolved = path

        // Act
        let verdict = Self.policy.verdict(resolvedPath: resolved, device: 1)

        // Assert
        #expect(verdict == .refused(.hidden))
    }

    /// `~/library`, `~/LIBRARY` and a decomposed or precomposed `Library` all count as under `~/Library`, because APFS
    /// compares names case- and normalisation-insensitively.
    @Test(arguments: ["/Users/alice/library/Messages/chat.db", "/Users/alice/LIBRARY/Keychains/x", "/Users/ALICE/Library/x", "/Users/alice/LiBrArY/x"])
    func libraryIsRefusedWhateverItsCaseOrForm(path: String) {
        // Arrange
        let resolved = path

        // Act
        let verdict = Self.policy.verdict(resolvedPath: resolved, device: 1)

        // Assert
        #expect(verdict == .refused(.library))
    }

    /// A home folder whose name the caller wrote precomposed is the same folder as its decomposed form.
    @Test func homeFolderMatchesAcrossNormalisationForms() {
        // Arrange
        let policy = FileReadPolicy(home: "/Users/Ren\u{00E9}e", dataRoot: "/Users/Ren\u{00E9}e/Fabric Data", bootDevices: [1])

        // Act
        let decomposed = policy.verdict(resolvedPath: "/Users/Rene\u{0301}e/Library/Mail/x", device: 1)
        let ordinary = policy.verdict(resolvedPath: "/Users/rene\u{0301}e/Documents/a.pdf", device: 1)

        // Assert
        #expect(decomposed == .refused(.library))
        #expect(ordinary == .allowed)
    }

    /// Another Mac's home Library on an external disk, a Time Machine "Backups of" volume and a `Backups.backupdb`
    /// path are refused as Library, on a volume that is not the boot volume.
    @Test(arguments: [
        "/Volumes/Backup/Users/me/Library/Messages/chat.db", "/Volumes/Backups of Alice's Mac/2026-01-01-000000/Data/Users/alice/Library/x",
        "/Volumes/TM/Backups.backupdb/Mac/Latest/x",
    ])
    func backupLibrariesOnOtherVolumesAreRefused(path: String) {
        // Arrange
        let resolved = path

        // Act
        let verdict = Self.policy.verdict(resolvedPath: resolved, device: 7)

        // Assert
        #expect(verdict == .refused(.library))
    }

    /// A `/Volumes/Macintosh HD/...` path on the boot volume's devices is judged as the path it names: an ordinary
    /// home path passes, a Library path and a system path are refused.
    @Test func bootVolumePathIsJudgedAsThePathItNames() {
        // Arrange
        let paths = [
            "/Volumes/Macintosh HD/Users/alice/Documents/a.pdf", "/Volumes/Macintosh HD/Users/alice/Library/x", "/Volumes/Macintosh HD/etc/passwd",
        ]

        // Act
        let verdicts = paths.map { Self.policy.verdict(resolvedPath: $0, device: 2) }

        // Assert
        #expect(verdicts == [.allowed, .refused(.library), .refused(.outsideHome)])
    }

    /// Ordinary paths in the home folder and on an external volume pass.
    @Test(arguments: [["/Users/alice/Documents/report.pdf", "1"], ["/Users/alice/Desktop/photo.jpg", "2"], ["/Volumes/USB/photos/a.jpg", "9"]])
    func ordinaryPathsPass(path: [String]) {
        // Arrange
        let device = Int64(path[1])!

        // Act
        let verdict = Self.policy.verdict(resolvedPath: path[0], device: device)

        // Assert
        #expect(verdict == .allowed)
    }

    /// The file step's argument digest changes when the device, inode, size or modification time does, and holds
    /// otherwise, so a changed file asks again.
    @Test func fileStepDigestFollowsTheFilesIdentity() throws {
        // Arrange
        let base = BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 1, inode: 5, size: 10, modifiedSeconds: 100, modifiedNanoseconds: 3)
        let changed = [
            BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 2, inode: 5, size: 10, modifiedSeconds: 100, modifiedNanoseconds: 3),
            BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 1, inode: 6, size: 10, modifiedSeconds: 100, modifiedNanoseconds: 3),
            BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 1, inode: 5, size: 11, modifiedSeconds: 100, modifiedNanoseconds: 3),
            BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 1, inode: 5, size: 10, modifiedSeconds: 101, modifiedNanoseconds: 3),
            BridgeFileStat(resolvedPath: "/Users/alice/a.pdf", device: 1, inode: 5, size: 10, modifiedSeconds: 100, modifiedNanoseconds: 4),
        ]

        // Act
        let first = try FileIntakeStep.digest(path: "/Users/alice/a.pdf", stat: base)
        let again = try FileIntakeStep.digest(path: "/Users/alice/a.pdf", stat: base)
        let others = try changed.map { try FileIntakeStep.digest(path: "/Users/alice/a.pdf", stat: $0) }

        // Assert
        #expect(first == again)
        #expect(others.allSatisfy { $0 != first })
        #expect(Set(others.map(\.bytes)).count == others.count)
    }
}
