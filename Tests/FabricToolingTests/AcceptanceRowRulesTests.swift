import FabricTestScratchTesting
import Foundation
import Testing

/// The rule every acceptance rows file keeps on signals (`scripts/acceptance/rowcheck.py`, checked by
/// `test_rowcheck.py`), which the runner also checks before it loads any rows file: no `os.kill` or `os.killpg`, no
/// `signal.pthread_kill`, no `kill`, `pkill` or `killall` program, no import of kit's private `_send`; a row kills or
/// freezes its app only through `App.kill`, `App.freeze` and `App.resume`. Every rows file in the folder keeps it. A rows
/// file develop deleted, or two files declaring one row, is named with the way to take the folder whole again. A row that
/// uses a facility only a debug build has (fault injection) declares it, nothing names one outside such a row, and on a
/// release-configuration copy the runner counts such a row as not applicable without starting anything. A row finds a
/// control by its title or its description (`kit.named`), never one of the two alone, except in the files listed with
/// their reason in `rowcheck.SINGLE_FIELD_EXCEPTIONS`. No rows file brings a process to the front itself: only
/// `notify.raise_app` may, and only in a run with --may-come-forward.
@Suite(.scratchDirectory)
struct AcceptanceRowRulesTests {
    /// The checks that must run and pass, by name.
    static let checks = [
        "test_os_kill_and_killpg_are_found", "test_an_alias_of_os_is_followed",
        "test_importing_kill_from_os_or_pthread_kill_from_signal_is_found", "test_kits_private_send_is_found_imported_or_used",
        "test_the_kill_programs_are_found_in_a_command_list_or_string",
        "test_the_apps_own_calls_and_a_rows_own_child_process_are_allowed",
        "test_words_about_kill_in_titles_and_notes_are_not_commands", "test_every_rows_file_keeps_the_rule",
        "test_a_file_develop_deleted_is_stale", "test_a_new_file_or_one_develop_has_again_is_not_stale",
        "test_a_duplicate_row_names_both_files_and_the_fix",
        "test_a_row_using_fault_injection_without_declaring_it_is_found", "test_a_row_that_declares_it_passes",
        "test_fault_injection_named_outside_a_row_is_found",
        "test_a_debug_only_row_is_not_applicable_on_a_release_copy_and_starts_nothing",
        "test_the_summary_counts_not_applicable_apart", "test_l1_is_the_row_that_declares_fault_injection",
        "test_a_button_found_by_its_title_alone_is_found",
        "test_a_control_found_by_its_description_alone_or_its_start_is_found",
        "test_either_field_a_window_a_sheet_or_a_menu_item_is_allowed", "test_a_listed_exception_is_not_reported_and_says_why",
        "test_the_drivers_raise_in_a_rows_file_is_found", "test_notify_raise_app_and_words_about_raising_are_allowed",
    ]

    /// Every named check runs and passes, and the module passes as a whole.
    @Test func everyRowsFileKeepsTheSignalRule() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-p", "test_rowcheck.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        let passed = Set(result.standardError.split(separator: "\n").filter { $0.hasSuffix(" ... ok") }.compactMap { $0.split(separator: " ").first.map(String.init) })
        #expect(Self.checks.filter { !passed.contains($0) } == [], "\(result.standardError)")
    }
}
