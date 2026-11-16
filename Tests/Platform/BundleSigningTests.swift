import FabricTestScratchTesting
import Foundation
import Testing

/// The signing rules `scripts/bundle.sh` enforces (backbone 1.4; PN 1.2.2; EI K10, K11; ES 1.12 steps 7 and 8):
/// one Apple Development identity named by SHA-1 in `Identity.plist`, ad hoc only for unit-test bundles, and a
/// designated requirement that stays the same across rebuilds.
///
/// The identity checks run against the owner's real login keychain: `security find-identity` and `codesign`
/// read it without a prompt (the key's access list allows `codesign`), and nothing here writes it.
@Suite(.scratchDirectory) struct BundleSigningTests {
    /// A self-signed certificate is never a valid code-signing identity, so an `Identity.plist` naming one (or
    /// any fingerprint `find-identity -v` does not list) is refused before anything is built; ad-hoc signing is
    /// refused without `--test-bundle`, whether asked of the assembly or of `sign`; and `verify` refuses an
    /// ad-hoc-signed bundle. Weaker oracle: no self-signed identity is created in the owner's keychain, so the
    /// self-signed case is the unlisted fingerprint it reduces to (`find-identity -v` never lists an untrusted
    /// certificate), and a self-signed signature is covered by the `anchor apple generic` check of `verify`.
    @Test func bundleRefusesSelfSignedAndUnlistedAdHoc() throws {
        // Arrange
        let output = try Repository.scratchFolder(named: "bundle-output")
        let unlisted = try Self.identityPlist(naming: String(repeating: "0", count: 40))
        let adHoc = try TinyBundle.make()
        try adHoc.signAdHoc()

        // Act
        let selfSigned = try Processes.script("bundle.sh", ["--channel", "development", "--identity-plist", unlisted.path(), "--output", output.path()])
        let unlistedAssembly = try Processes.script("bundle.sh", ["--sign", "adhoc", "--output", output.path()])
        let unlistedSign = try Processes.script("bundle.sh", ["sign", adHoc.url.path(), "--sign", "adhoc"])
        let unlistedVerify = try Processes.script("bundle.sh", ["verify", adHoc.url.path()])

        // Assert
        #expect(selfSigned.status == 1)
        #expect(selfSigned.standardError.contains("is not a valid code-signing identity"))
        #expect(unlistedAssembly.status == 1)
        #expect(unlistedAssembly.standardError.contains("ad-hoc signing is refused outside --test-bundle"))
        #expect(unlistedSign.status == 1)
        #expect(unlistedSign.standardError.contains("ad-hoc signing is refused outside --test-bundle"))
        #expect(unlistedVerify.status == 1)
        #expect(unlistedVerify.standardError.contains("contains a cdhash"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path()).isEmpty)
    }

    /// Signed by `bundle.sh sign` with the identity of `Identity.plist`, the designated requirement names the
    /// bundle identifier, Apple's anchor, the identity's leaf and the developer intermediate's marker, and holds no
    /// `cdhash`, so it is the same for every rebuild (EI K11).
    @Test func designatedRequirementHasNoCdhash() throws {
        // Arrange
        let bundle = try TinyBundle.make()
        let name = try Self.identityName()

        // Act
        let signing = try Processes.script("bundle.sh", ["sign", bundle.url.path()])
        let requirement = try bundle.designatedRequirement()

        // Assert
        #expect(signing.status == 0)
        #expect(!requirement.contains("cdhash"))
        #expect(requirement.contains("identifier \"\(bundle.identifier)\" and anchor apple generic"))
        #expect(requirement.contains("certificate leaf[subject.CN] = \"\(name)\""))
        #expect(requirement.contains("certificate 1[field.1.2.840.113635.100.6.2.1]"))
    }

    /// A unit-test bundle may be signed ad hoc, and only with `--test-bundle`: its requirement is then the
    /// per-build `cdhash`, which `verify --test-bundle` accepts.
    @Test func adHocSignatureIsAcceptedOnlyForATestBundle() throws {
        // Arrange
        let bundle = try TinyBundle.make()

        // Act
        let signing = try Processes.script("bundle.sh", ["sign", bundle.url.path(), "--test-bundle", "--sign", "adhoc"])
        let verification = try Processes.script("bundle.sh", ["verify", bundle.url.path(), "--test-bundle"])
        let requirement = try bundle.designatedRequirement()

        // Assert
        #expect(signing.status == 0)
        #expect(verification.status == 0)
        #expect(requirement.contains("cdhash H\""))
    }

    /// A suite bundle is a real bundle, so `--test-bundle` is refused for it before anything is built.
    @Test func suiteBundleRefusesTheTestBundleFlag() throws {
        // Arrange
        let output = try Repository.scratchFolder(named: "bundle-output")

        // Act
        let outcome = try Processes.script(
            "bundle.sh", ["--suite", "gui", "--test-bundle", "--sign", "adhoc", "--output", output.path()])

        // Assert
        #expect(outcome.status == 1)
        #expect(outcome.standardError.contains("a gui suite bundle is a real bundle"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path()).isEmpty)
    }

    /// A launch-agent plist whose `ProgramArguments` differ from the template's (here the old two-element
    /// `--role agent`) fails the post-signing check, so a bundle whose plist and parser disagree is never finished
    /// (backbone 1.4.1).
    @Test func bundleWhosePlistArgumentsDifferFromTheTemplateIsRefused() throws {
        // Arrange
        let bundle = try TinyBundle.make(agentArguments: ["Contents/MacOS/Fabric", "--role", "agent"])

        // Act
        let outcome = try Processes.script("bundle.sh", ["sign", bundle.url.path()])

        // Assert
        #expect(outcome.status == 1)
        #expect(outcome.standardError.contains("differ from the template's"))
    }

    /// A copy of `Identity.plist` whose `SigningIdentity` is `fingerprint`.
    private static func identityPlist(naming fingerprint: String) throws -> URL {
        let url = try Repository.scratchFolder(named: "identity-plist").appending(path: "Identity.plist")
        try FileManager.default.copyItem(at: Repository.identityPlist, to: url)
        try Processes.tool("/usr/bin/plutil", ["-replace", "SigningIdentity", "-string", fingerprint, url.path()])
        return url
    }

    /// The common name of the identity `Identity.plist` names, as `security find-identity` lists it; also the leaf
    /// `TestDriverChecks` expects in the driver's requirement.
    static func identityName() throws -> String {
        let fingerprint = try Repository.plistString("SigningIdentity", in: Repository.identityPlist)
        let listing = try Processes.tool("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"]).standardOutput
        let line = try #require(listing.split(separator: "\n").first { $0.contains(fingerprint) })
        let quoted = line.split(separator: "\"", omittingEmptySubsequences: false)
        return String(try #require(quoted.dropFirst().first))
    }
}
