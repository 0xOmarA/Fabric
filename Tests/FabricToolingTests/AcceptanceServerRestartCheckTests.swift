import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's homeservers (`kit.Server`, `kit.SynapseServer`, checked by
/// `scripts/acceptance/test_kit_servers.py`): a row's `stop()` then `start()` restarts the server on the same database,
/// media store, configuration and secrets with its log continued and without registering its admin or token again; a
/// fresh server on a folder holding an old database starts from an empty one; a start while the server runs first ends
/// the process it started; `restart(changes)` brings it back on its state with changed configuration in each server's
/// own words, each key once, and `log_text()` reads its own log; a port its process does not listen on refuses the
/// start and ends only its own, while a port
/// check that cannot answer in time leaves the start to the process being alive; and the template's
/// Synapse is built inside the row's folder, where the runner's guard ends it. On 2026-11-13 row C1 run on Synapse
/// stopped in its retry part with FileExistsError on the row's `db`. No real server runs. The module runs in the
/// system's Python, isolated and without writing bytecode; every check named here must run and pass, and the module
/// must hold exactly as many, so a check that stopped being discovered fails too.
@Suite(.scratchDirectory)
struct AcceptanceServerRestartCheckTests {
    /// The checks `test_kit_servers.py` holds, by name.
    static let checks = [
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

    /// Every named check runs and passes, and the module runs exactly as many checks.
    @Test func serverRestartChecksPassEveryCheck() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"),
            arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-t", folder, "-p", "test_kit_servers.py"])

        // Assert
        #expect(result.status == 0, "\(result.standardError)")
        let passed = Set(result.standardError.split(separator: "\n").filter { $0.hasSuffix(" ... ok") }.compactMap { $0.split(separator: " ").first.map(String.init) })
        #expect(Self.checks.filter { !passed.contains($0) } == [], "\(result.standardError)")
        #expect(result.standardError.contains("\nRan \(Self.checks.count) tests in "), "\(result.standardError)")
    }
}
