import FabricTestScratchTesting
import Foundation
import Testing

/// Each module runs in its own interpreter so imports, environment changes and patched clocks stay local.
/// A successful exit alone would also accept a module whose tests were no longer discovered.
@Suite(.scratchDirectory)
struct PythonUnitTests {
    struct Module: Sendable, CustomTestStringConvertible {
        let path: String
        let count: Int?
        let required: [String]

        init(_ path: String, count: Int? = nil, required: [String] = []) {
            self.path = path
            self.count = count
            self.required = required
        }

        var testDescription: String { path }
    }

    @Test(arguments: modules)
    func moduleChecksPass(_ module: Module) async throws {
        // Arrange
        let file = Tooling.repositoryRoot.appending(path: module.path)
        let folder = file.deletingLastPathComponent().path(percentEncoded: false)
        let python = module.path.hasPrefix("Tests/Peers/")
            ? Tooling.repositoryRoot.appending(path: ".tools/venv/bin/python")
            : URL(filePath: "/usr/bin/python3")

        // Act
        let result = try await Tooling.run(
            python,
            arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-t", folder, "-p", file.lastPathComponent])

        // Assert
        let report = result.standardError
        #expect(result.status == 0, "\(report)")
        if let count = module.count {
            #expect(report.contains("\nRan \(count) tests in "), "\(report)")
        }
        if !module.required.isEmpty {
            let passed = Set(report.split(separator: "\n").filter { $0.hasSuffix(" ... ok") }.compactMap { $0.split(separator: " ").first.map(String.init) })
            #expect(module.required.filter { !passed.contains($0) } == [], "\(report)")
        }
    }

    static let modules = [
        Module("Tests/Peers/nio/test_failure_description.py", count: 3),
        Module("Tests/Peers/nio/test_no_wall_clock_end.py", count: 2),
        Module("Tests/Peers/proxy/test_clock.py", count: 12),
        Module("Tests/Peers/proxy/test_older_server.py", count: 6),
        Module("Tests/Peers/proxy/test_refusal.py", count: 3),
        Module("Tests/Peers/proxy/test_timers.py", count: 20),
        Module("Tests/Peers/proxy/test_upstream.py", count: 10),
        Module("Tests/Peers/proxy/test_virtual_long_poll.py", count: 52),
        Module("scripts/acceptance/test_backends.py", count: 14),
        Module("scripts/acceptance/test_check_strength.py", count: 64),
        Module("scripts/acceptance/test_first_contact.py", count: 9),
        Module("scripts/acceptance/test_first_run.py", count: 7),
        Module("scripts/acceptance/test_kit_background.py", count: 27),
        Module("scripts/acceptance/test_kit_build.py", count: 3),
        Module("scripts/acceptance/test_kit_clicks.py", count: 6),
        Module("scripts/acceptance/test_kit_crash.py", count: 8),
        Module("scripts/acceptance/test_kit_defaults.py", count: 3),
        Module("scripts/acceptance/test_kit_driver.py", count: 9),
        Module("scripts/acceptance/test_kit_guard.py", count: 7),
        Module("scripts/acceptance/test_kit_servers.py", count: serverRestarts.count, required: serverRestarts),
        Module("scripts/acceptance/test_kit_steps.py", count: 20),
        Module("scripts/acceptance/test_kit_store_ownership.py", required: storeOwnership),
        Module("scripts/acceptance/test_nio_peers.py", count: 8),
        Module("scripts/acceptance/test_rowcheck.py", required: rowRules),
        Module("scripts/preview/test_settings.py", required: previewSettings),
    ]

    static let previewSettings = [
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
        "test_isolation_read_for_every_bundle_is_not_gated",
        "test_the_app_modules_follow_the_package_graph",
        "test_the_compiled_channel_is_read_from_the_getter_and_a_tests_copy_fails",
        "test_the_debug_only_code_is_named_in_an_executable_and_what_stays_is_not",
        "test_the_test_copy_trust_and_system_event_settings_are_read_only_on_the_suite_path",
        "test_the_test_copys_crash_file_is_named_in_an_executable_and_its_empty_installer_is_not",
    ]

    static let rowRules = [
        "test_os_kill_and_killpg_are_found", "test_an_alias_of_os_is_followed",
        "test_importing_kill_from_os_or_pthread_kill_from_signal_is_found", "test_kits_private_send_is_found_imported_or_used",
        "test_the_kill_programs_are_found_in_a_command_list_or_string",
        "test_the_apps_own_calls_and_a_rows_own_child_process_are_allowed",
        "test_words_about_kill_in_titles_and_notes_are_not_commands",
        "test_interactive_sandbox_only_runs_by_request", "test_the_three_measurements_are_marked",
        "test_the_file_names_every_row_the_runner_has_with_a_known_result",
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

    static let serverRestarts = [
        "test_a_first_start_on_a_folder_holding_a_database_starts_empty",
        "test_a_port_check_that_cannot_answer_in_time_leaves_the_start_to_the_process",
        "test_a_port_held_by_another_process_refuses_the_start_and_ends_only_its_own",
        "test_a_restart_keeps_the_database_folder_and_continues_the_log",
        "test_a_restart_keeps_the_database_media_configuration_and_log",
        "test_a_restart_registers_no_admin_and_no_registration_token_again",
        "test_a_start_while_running_ends_the_servers_own_process_first",
        "test_a_synapse_restart_with_changes_writes_them_to_its_second_configuration_and_keeps_its_state",
        "test_a_tuwunel_restart_with_changes_replaces_each_key_once_and_keeps_its_state",
        "test_log_text_reads_each_servers_own_log",
        "test_the_build_runs_in_the_work_folder_and_lands_in_the_cache",
        "test_the_template_is_built_inside_the_rows_folder",
    ]

    static let storeOwnership = [
        "test_a_parked_descriptor_and_a_waiter_are_evidence_not_owners",
        "test_a_writer_connection_outside_the_lock_fails",
        "test_no_process_no_owner",
        "test_the_lock_holder_with_a_writer_connection_owns",
        "test_writer_connections_in_two_lock_holders_fail",
    ]
}
