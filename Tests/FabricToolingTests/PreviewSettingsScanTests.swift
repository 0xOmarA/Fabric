import FabricTestScratchTesting
import Foundation
import Testing

/// The settings scan of the owner's build check (`scripts/preview/test_settings.py`, over `scripts/preview/settings.py`):
/// every environment variable and argument named in the modules the app is built from is found in the code, not in a
/// list, and classified as read only behind the suite gates (a function every caller of which, or a switch branch every
/// case of which is built, on the suite path), passed on to a child (a list of them over several lines included), or
/// read in every release build for a stated reason; code a release build leaves out (`#if DEBUG`) is not scanned and
/// its other branches are; a new setting read anywhere else fails the scan by name, a reader that stops returning the
/// production options first fails it, and the real sources hold no unclassified setting; the test copy's trust and
/// system-event settings (`check.SUITE_ONLY`) are read only behind the gates. The release executable holds
/// none of the debug-only crash-point reader (its string and symbols), and an executable that cannot be read fails that
/// check. The executable's compiled channel is read from `BuildIdentity.channel`'s getter, and a tests-channel copy
/// fails. Every check named here must run and pass.
@Suite(.scratchDirectory)
struct PreviewSettingsScanTests {
    /// The checks that must run and pass, by name.
    static let checks = [
        "test_a_branch_of_a_case_built_only_on_the_suite_path_is_on_it",
        "test_a_case_also_built_outside_the_suite_path_does_not_gate_its_branch",
        "test_a_condition_is_read_as_a_release_build_reads_it",
        "test_a_helper_also_called_outside_the_suite_path_is_not_gated",
        "test_a_list_of_passed_on_settings_over_several_lines_is_no_read",
        "test_a_message_naming_a_setting_and_a_comment_are_not_reads",
        "test_a_new_setting_read_outside_the_suite_path_fails_by_name",
        "test_a_reader_that_no_longer_returns_the_production_options_first_is_refused",
        "test_an_executable_that_cannot_be_read_fails_the_check",
        "test_code_a_release_build_leaves_out_is_not_scanned_and_its_other_branch_is",
        "test_every_setting_behind_the_gates_is_gated",
        "test_every_setting_of_the_real_app_is_classified",
        "test_isolation_read_for_every_bundle_is_not_gated",
        "test_the_app_modules_follow_the_package_graph",
        "test_the_compiled_channel_is_read_from_the_getter_and_a_tests_copy_fails",
        "test_the_debug_only_code_is_named_in_an_executable_and_what_stays_is_not",
        "test_the_test_copy_trust_and_system_event_settings_are_read_only_on_the_suite_path",
        "test_the_test_copys_crash_file_is_named_in_an_executable_and_its_empty_installer_is_not",
    ]

    /// Every named check of the module runs and passes, and the module passes as a whole.
    @Test func everySettingOfTheAppIsClassified() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/preview", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-p", "test_settings.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        let passed = Set(result.standardError.split(separator: "\n").filter { $0.hasSuffix(" ... ok") }.compactMap { $0.split(separator: " ").first.map(String.init) })
        #expect(Self.checks.filter { !passed.contains($0) } == [], "\(result.standardError)")
    }
}
