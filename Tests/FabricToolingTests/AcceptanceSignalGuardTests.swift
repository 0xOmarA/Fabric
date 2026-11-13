import FabricTestScratchTesting
import Foundation
import Testing

/// The acceptance runner's guards on signalling processes (`scripts/acceptance/test_kit_signals.py`): a pid of -1, 0
/// or 1 is never signalled, a clean-up refuses an empty folder, `/`, the runner's root, the working directory, a folder
/// outside an instance and a symlink out of one, it signals nothing when a target runs something outside the folder or
/// there are more targets than the ceiling, SIGKILL reaches only processes the runner recorded, the in-app driver
/// (`axdrive --in-app`) names a process only as an argument and signals none, even for a pid of -1, and Synapse's
/// interpreter is signalled only as a homeserver whose configuration lies inside the folder. On 2026-11-13 a launch
/// macOS refused reported pid -1 and `os.kill(-1, SIGTERM)` ended the owner's session. The module sends signals only to
/// sleepers it starts.
///
/// Every check named here must run and pass, so a check that stopped being discovered fails; checks the module gains
/// later need no change here (several branches add them at once).
@Suite(.scratchDirectory)
struct AcceptanceSignalGuardTests {
    /// The checks that must run, as `unittest -v` names them: `<method> (test_kit_signals.<class>)`.
    static let required = [
        "test_an_empty_or_root_folder_signals_nothing (test_kit_signals.Folder)",
        "test_an_instance_folder_and_a_row_folder_pass (test_kit_signals.Folder)",
        "test_folders_outside_an_instance_are_refused (test_kit_signals.Folder)",
        "test_the_working_directory_is_refused_even_inside_an_instance (test_kit_signals.Folder)",
        "test_an_app_record_of_minus_one_driven_in_app_signals_nothing (test_kit_signals.InAppDriver)",
        "test_a_recorded_minus_one_is_dropped_never_sent (test_kit_signals.Stop)",
        "test_a_recorded_process_running_something_outside_signals_nothing (test_kit_signals.Stop)",
        "test_descendants_of_a_recorded_process_stop (test_kit_signals.Stop)",
        "test_more_than_the_ceiling_signals_nothing (test_kit_signals.Stop)",
        "test_recorded_and_strays_inside_stop_and_a_bystander_naming_the_folder_lives (test_kit_signals.Stop)",
        "test_sigkill_goes_to_recorded_processes_only (test_kit_signals.Stop)",
        "test_a_recorded_synapse_of_the_folder_stops (test_kit_signals.SynapseGuard)",
        "test_a_synapse_of_the_folder_left_running_is_a_stray (test_kit_signals.SynapseGuard)",
        "test_another_instances_synapse_signals_nothing (test_kit_signals.SynapseGuard)",
        "test_the_interpreter_running_a_peer_signals_nothing (test_kit_signals.SynapseGuard)",
        "test_a_launch_reporting_minus_one_names_no_process (test_kit_signals.ValidPid)",
        "test_alive_never_checks_a_broadcast (test_kit_signals.ValidPid)",
        "test_broadcast_group_and_own_pids_are_never_valid (test_kit_signals.ValidPid)",
        "test_send_refuses_minus_one_and_sends_nothing (test_kit_signals.ValidPid)",
    ]

    /// Every check of the module passes, and each check named in `required` ran and passed.
    @Test func everySignalGuardHolds() async throws {
        // Arrange
        let folder = Tooling.repositoryRoot.appending(path: "scripts/acceptance", directoryHint: .isDirectory).path(percentEncoded: false)

        // Act
        let result = try await Tooling.run(
            URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-m", "unittest", "discover", "-v", "-s", folder, "-p", "test_kit_signals.py"])

        // Assert
        let passed = Set(
            result.standardError.split(separator: "\n").compactMap { line in
                line.hasSuffix(" ... ok") ? String(line.dropLast(" ... ok".count)) : nil
            })
        #expect(result.status == 0, "\(result.standardError)")
        #expect(Self.required.filter { !passed.contains($0) } == [], "\(result.standardError)")
    }
}
