"""The settings scan of scripts/preview/check.py (settings.py): every setting the app's code can be given is found and
classified, and one that is not fails by name.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/preview -p test_settings.py
"""

from __future__ import annotations

import contextlib
import io
import shutil
import tempfile
import unittest
from pathlib import Path
from typing import Dict

import check
import settings

REPO = Path(__file__).resolve().parents[2]

# A small app in the shape of the real one: the two readers with their gates, the isolation check handed only a marked
# bundle, a setting constant in a type of its own, a helper of the suite path, a forwarder and a message that mentions a
# setting.
APP = '''
package struct AppLaunchOptions {
    package static let suiteKey = "FabricTestSuite"
    package static func read(bundle: Bundle, arguments: [String], environment: [String: String]) throws(SuiteRefusal) -> AppLaunchOptions {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return .production
        }
        return try suite(arguments: arguments, environment: environment)
    }
    package static func suite(arguments: [String], environment: [String: String]) throws(SuiteRefusal) -> AppLaunchOptions {
        let report = environment["FABRIC_APP_REPORT"]
        let frames = environment[Frames.variable] == "timer"
        let skip = arguments.contains("--no-agent-registration")
        let job = AgentJobChoice.suite(environment: environment)
        return AppLaunchOptions(report: report, frames: frames, files: files(in: environment), job: job)
    }
    private static func files(in environment: [String: String]) -> String? {
        environment["FABRIC_SUITE_CHOOSE"]
    }
}

package enum Frames {
    /// Named in a comment: "FABRIC_IN_A_COMMENT".
    package static let variable = "FABRIC_SUITE_FRAMES"
}
'''
AGENT = '''
package struct AgentLaunchOptions {
    package static func read(bundle: Bundle, environment: [String: String], time: TimeSource) throws(SuiteRefusal) -> AgentLaunchOptions {
        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return .production(time: time)
        }
        let job = environment["FABRIC_DATA_JOB"]
        return AgentLaunchOptions(job: job)
    }
}
'''
ISOLATION = '''
package enum ProcessIsolation {
    package static func of(mark: SuiteMark, environment: [String: String]) throws(SuiteRefusal) -> ProcessIsolation {
        switch mark {
        case .production: .production
        case .suite: .suite(try SuiteIsolation.check(environment: environment))
        }
    }
}

package struct SuiteIsolation {
    package static let dataRootVariable = "FABRIC_DATA_ROOT"
    package static func check(environment: [String: String]) throws(SuiteRefusal) -> SuiteIsolation {
        guard let path = environment[dataRootVariable] else {
            throw .noDataRoot
        }
        return SuiteIsolation(root: path)
    }
}
'''
FORWARDING = '''
package enum AgentJobChoice {
    case bundleItem
    case launchdJob(label: String)

    package static let variable = "FABRIC_AGENT_LABEL"

    package static func suite(environment: [String: String]) -> AgentJobChoice {
        guard let label = environment[variable] else {
            return .bundleItem
        }
        return .launchdJob(label: label)
    }

    package func registration(environment: [String: String]) -> Registration {
        switch self {
        case .bundleItem:
            return ServiceManagementRegistration()
        case .launchdJob(let label):
            return LaunchdJobRegistration(label: label, forwarded: LaunchdJobRegistration.forwarded(from: environment))
        }
    }
}

package struct LaunchdJobRegistration {
    package static let forwardedVariables = [
        SuiteIsolation.dataRootVariable, "FABRIC_KEYCHAIN_RUN", AgentJobChoice.variable, LaunchctlExecutor.variable,
    ]
    package init(label: String, forwarded: [String: String]) {
        executor = .suite(forwarded: forwarded)
    }
    package static func forwarded(from environment: [String: String]) -> [String: String] {
        environment.filter { forwardedVariables.contains($0.key) }
    }
}

package enum LaunchctlExecutor {
    case direct
    case runner(String)
    package static let variable = "FABRIC_SUITE_LAUNCHD"
    package static func suite(forwarded: [String: String]) -> LaunchctlExecutor {
        guard let path = forwarded[variable] else {
            return .direct
        }
        return .runner(path)
    }
}

struct UploadProgress {
    init(label: String, fraction: Double) {}
    init(names: [String]) {
        self.init(label: "uploading", fraction: 0)
    }
}
'''
WINDOW = '''
package enum WindowScreenRequest {
    package static let variable = "FABRIC_WINDOW_SCREEN"
    package static func asksForBuiltin(_ environment: [String: String]) -> Bool {
        environment[variable] == "builtin"
    }
    static func refusal() -> String {
        "a copy started without \\(Frames.variable) uses its display link"
    }
}
'''


class SettingsScanTests(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp(prefix="fabric-settings-"))

    def tearDown(self) -> None:
        shutil.rmtree(self.root, ignore_errors=True)

    def tree(self, files: Dict[str, str]) -> settings.Scan:
        for relative, text in files.items():
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        return settings.Scan(self.root, sorted({relative.split("/")[0] for relative in files}))

    def app(self, **changes: str) -> Dict[str, str]:
        files = {
            "FabricAppRole/Launch/AppLaunchOptions.swift": APP,
            "FabricAgentRole/AgentLaunchOptions.swift": AGENT,
            "FabricCore/Launch/SuiteIsolation.swift": ISOLATION,
            "FabricPlatform/Registration/LaunchdJobRegistration.swift": FORWARDING,
            "FabricCore/Launch/WindowScreenRequest.swift": WINDOW,
        }
        files.update(changes)
        return files

    def test_every_setting_behind_the_gates_is_gated(self) -> None:
        scan = self.tree(self.app())
        self.assertEqual(scan.gate_problems, [])
        classes = {s.name: s.classification for s in scan.settings.values()}
        for name in ("FABRIC_APP_REPORT", "FABRIC_SUITE_FRAMES", "--no-agent-registration", "FABRIC_SUITE_CHOOSE",
                     "FABRIC_DATA_JOB", "FABRIC_DATA_ROOT"):
            self.assertEqual(classes[name], "gated", name)
        self.assertEqual(classes["FABRIC_KEYCHAIN_RUN"], "forwarded")
        self.assertEqual(classes["FABRIC_AGENT_LABEL"], "gated")
        self.assertEqual(classes["FABRIC_WINDOW_SCREEN"], "always")
        self.assertEqual(scan.unclassified(), [])

    def test_a_new_setting_read_outside_the_suite_path_fails_by_name(self) -> None:
        scan = self.tree(self.app(**{"FabricUI/Window/Theme.swift": '''
struct Theme {
    static func current() -> String? {
        ProcessInfo.processInfo.environment["FABRIC_THEME"]
    }
}
'''}))
        found = scan.unclassified()
        self.assertEqual(len(found), 1, found)
        self.assertTrue(found[0].startswith("FABRIC_THEME (read off the suite path at Sources/FabricUI/Window/Theme.swift:4"),
                        found)

    def test_a_helper_also_called_outside_the_suite_path_is_not_gated(self) -> None:
        caller = '''
struct Picker {
    static func choice() -> String? {
        AppLaunchOptions.files(in: ProcessInfo.processInfo.environment)
    }
}
'''
        scan = self.tree(self.app(**{"FabricUI/Files/Picker.swift": caller}))
        self.assertEqual(scan.settings["FABRIC_SUITE_CHOOSE"].classification, "unclassified")
        self.assertIn("FABRIC_SUITE_CHOOSE", " ".join(scan.unclassified()))

    def test_a_reader_that_no_longer_returns_the_production_options_first_is_refused(self) -> None:
        ungated = APP.replace('''        guard bundle.object(forInfoDictionaryKey: suiteKey) is String else {
            return .production
        }
''', "")
        scan = self.tree(self.app(**{"FabricAppRole/Launch/AppLaunchOptions.swift": ungated}))
        self.assertEqual(len(scan.gate_problems), 1, scan.gate_problems)
        self.assertIn("AppLaunchOptions.read", scan.gate_problems[0])
        self.assertIn("FABRIC_APP_REPORT", " ".join(scan.unclassified()))

    def test_isolation_read_for_every_bundle_is_not_gated(self) -> None:
        open_isolation = ISOLATION.replace("case .production: .production\n        case .suite: .suite(try SuiteIsolation.check(",
                                           "case .production, .suite: .suite(try SuiteIsolation.check(")
        scan = self.tree(self.app(**{"FabricCore/Launch/SuiteIsolation.swift": open_isolation}))
        self.assertIn("ProcessIsolation.of", " ".join(scan.gate_problems))
        self.assertIn("FABRIC_DATA_ROOT", " ".join(scan.unclassified()))

    def test_a_list_of_passed_on_settings_over_several_lines_is_no_read(self) -> None:
        scan = self.tree(self.app())
        forwarded = [u for u in scan.settings["FABRIC_KEYCHAIN_RUN"].uses]
        self.assertEqual([u.place for u in forwarded], ["forwarded"], forwarded)
        self.assertNotIn("ungated", [u.place for u in scan.settings["FABRIC_AGENT_LABEL"].uses])

    def test_a_branch_of_a_case_built_only_on_the_suite_path_is_on_it(self) -> None:
        scan = self.tree(self.app())
        self.assertEqual(scan.settings["FABRIC_SUITE_LAUNCHD"].classification, "gated")
        self.assertEqual(scan.unclassified(), [])

    def test_a_case_also_built_outside_the_suite_path_does_not_gate_its_branch(self) -> None:
        built = '''
struct Agent {
    static func start() -> Registration {
        AgentJobChoice.launchdJob(label: "app.fabric.mac.agent").registration(environment: [:])
    }
}
'''
        scan = self.tree(self.app(**{"FabricAgentRole/Agent.swift": built}))
        self.assertEqual(scan.settings["FABRIC_SUITE_LAUNCHD"].classification, "unclassified")
        self.assertIn("FABRIC_SUITE_LAUNCHD (read off the suite path at Sources/FabricPlatform/Registration/"
                      "LaunchdJobRegistration.swift:", " ".join(scan.unclassified()))

    def test_a_message_naming_a_setting_and_a_comment_are_not_reads(self) -> None:
        scan = self.tree(self.app())
        self.assertNotIn("FABRIC_IN_A_COMMENT", scan.settings)
        frames = scan.settings["FABRIC_SUITE_FRAMES"]
        self.assertEqual([u.file for u in frames.uses], ["FabricAppRole/Launch/AppLaunchOptions.swift"])

    def test_the_app_modules_follow_the_package_graph(self) -> None:
        modules = settings.app_modules((REPO / "Package.swift").read_text())
        self.assertTrue({"FabricAppRole", "FabricAgentRole", "FabricCore", "FabricPlatform"} <= modules, modules)
        self.assertFalse({m for m in modules if "Test" in m or m in ("FabricHostKit", "FabricPlatformProbe")}, modules)

    def test_every_setting_of_the_real_app_is_classified(self) -> None:
        modules = settings.app_modules((REPO / "Package.swift").read_text())
        scan = settings.Scan(REPO / "Sources", modules)
        self.assertEqual(scan.gate_problems, [])
        self.assertEqual(scan.unclassified(), [])
        self.assertIn("FABRIC_DATA_ROOT", scan.settings)
        # The crash points' reader is compiled into debug builds only, so a release build reads no such setting.
        self.assertNotIn("FABRIC_CRASH_POINTS", scan.settings)

    def test_the_test_copy_trust_and_system_event_settings_are_read_only_on_the_suite_path(self) -> None:
        # check.py's SUITE_ONLY list: each is found in the real sources and gated; a copy of the trust setting's read
        # moved off the suite path (into a reader every build runs) is classified otherwise, so the check would fail.
        # (A comment, not a docstring: unittest's verbose line must end in "... ok" for PreviewSettingsScanTests.)
        modules = settings.app_modules((REPO / "Package.swift").read_text())
        scan = settings.Scan(REPO / "Sources", modules)
        self.assertEqual({name: scan.settings[name].classification for name in check.SUITE_ONLY if name in scan.settings},
                         {name: "gated" for name in check.SUITE_ONLY})
        ungated = self.tree(self.app(**{"FabricNet/Transport/Trust.swift": '''
struct Trust {
    static func current() -> String? {
        ProcessInfo.processInfo.environment["FABRIC_SUITE_TRUST"]
    }
}
'''}))
        self.assertNotEqual(ungated.settings["FABRIC_SUITE_TRUST"].classification, "gated")

    def test_a_condition_is_read_as_a_release_build_reads_it(self) -> None:
        cases = {"DEBUG": False, "!DEBUG": True, "os(macOS)": None, "DEBUG && os(macOS)": False,
                 "DEBUG || os(macOS)": None, "!DEBUG || X": True, "!(DEBUG)": True, "(DEBUG": None}
        self.assertEqual({c: settings.release_value(c) for c in cases}, cases)

    def test_code_a_release_build_leaves_out_is_not_scanned_and_its_other_branch_is(self) -> None:
        reader = '''
struct Tuning {
    static func values(_ environment: [String: String]) -> [String?] {
        #if DEBUG
        let debugOnly = environment["FABRIC_DEBUG_ONLY"]
        #if os(macOS)
        let nested = environment["FABRIC_DEBUG_NESTED"]
        #endif
        #else
        let releaseElse = environment["FABRIC_RELEASE_ELSE"]
        #endif
        #if !DEBUG
        let releaseOnly = environment["FABRIC_RELEASE_ONLY"]
        #elseif os(macOS)
        let debugElseIf = environment["FABRIC_DEBUG_ELSEIF"]
        #endif
        #if os(macOS)
        let either = environment["FABRIC_EITHER"]
        #endif
        return [releaseElse, releaseOnly, either]
    }
}
'''
        scan = self.tree(self.app(**{"FabricUI/Tuning.swift": reader}))
        for dropped in ("FABRIC_DEBUG_ONLY", "FABRIC_DEBUG_NESTED", "FABRIC_DEBUG_ELSEIF"):
            self.assertNotIn(dropped, scan.settings)
        unclassified = " ".join(scan.unclassified())
        for kept, line in (("FABRIC_RELEASE_ELSE", 10), ("FABRIC_RELEASE_ONLY", 13), ("FABRIC_EITHER", 18)):
            self.assertIn(f"{kept} (read off the suite path at Sources/FabricUI/Tuning.swift:{line})", unclassified)

    def test_the_debug_only_code_is_named_in_an_executable_and_what_stays_is_not(self) -> None:
        strings = "Fabric\nFABRIC_CRASH_POINTS\nFABRIC_WINDOW_SCREEN\n"
        symbols = "\n".join([
            "0000000100001000 T FabricCore.CrashPoints.environmentVariable.unsafeMutableAddressor : Swift.String",
            "0000000100001010 t static FabricCore.CrashPoints.(environmentArming in _0A1B2C)() -> FabricCore.CrashPointArming",
            "0000000100001020 t FabricCore.CrashPoint.(debugReach in _0A1B2C)() -> FabricCore.CrashPointOutcome",
            "0000000100001030 T static FabricCore.CrashPoints.withRules<A, B>(_: [FabricCore.CrashPointRule]) -> A",
            "0000000100001040 T FabricCore.CrashPoint.reach() -> FabricCore.CrashPointOutcome",
            "0000000100001050 T FabricCore.CrashPointArming.init(environment: Swift.String?) -> FabricCore.CrashPointArming",
        ])
        found = check.debug_only_findings(strings, symbols)
        self.assertEqual(found, ['the string "FABRIC_CRASH_POINTS" (1 times)', "CrashPoints.environmentVariable (1 symbol lines)",
                                 "CrashPoints.(environmentArming in _) (1 symbol lines)",
                                 "CrashPoint.(debugReach in _) (1 symbol lines)"])
        stays = "\n".join(symbols.splitlines()[3:])
        self.assertEqual(check.debug_only_findings("Fabric\nFABRIC_WINDOW_SCREEN\n", stays), [])

    def test_the_test_copys_crash_file_is_named_in_an_executable_and_its_empty_installer_is_not(self) -> None:
        strings = "Fabric\nfabric test crash: \ncrashed at:\n"
        symbols = "\n".join([
            "0000000100002000 T _fabric_crash_file_install",
            "0000000100002010 t _handleCrash",
            "0000000100002020 t static FabricCore.CrashPoints.trap(at: Swift.String) -> Swift.Never",
            "0000000100002030 T static FabricCore.TestCrashFile.installInTestsChannel() -> ()",
        ])
        found = check.debug_only_findings(strings, symbols)
        self.assertEqual(found, ['the string "fabric test crash: " (1 times)', "CrashPoints.trap(at:) (1 symbol lines)",
                                 "fabric_crash_file_install (1 symbol lines)",
                                 "handleCrash (the crash file's signal handler) (1 symbol lines)"])
        self.assertEqual(check.debug_only_findings("Fabric\n", symbols.splitlines()[3]), [])

    def test_the_compiled_channel_is_read_from_the_getter_and_a_tests_copy_fails(self) -> None:
        cases = check.channel_cases(REPO)
        self.assertEqual(cases, ["release", "development", "tests"])
        getter = "{0}:\n(__TEXT,__text) section\n_$s10FabricCore13BuildIdentityO7channelAA7ChannelOvgZ:\n"
        release = getter + "000000010006f470\tmov\tw0, #0x0\n000000010006f474\tret\n"
        tests = getter + "00000001000e1860\tmov\tw0, #0x2\n00000001000e1864\tret\n"
        other = getter + "00000001000e1860\tadrp\tx8, 1 ; 0x1\n00000001000e1864\tldrb\tw0, [x8]\n"
        self.assertEqual([check.compiled_index(t) for t in (release, tests, other)], [0, 2, None])
        names = ("app.fabric.mac.tests", "Fabric Tests")
        asked = ("app.fabric.mac", "Fabric")
        real = {"CFBundleIdentifier": "app.fabric.mac", "CFBundleDisplayName": "Fabric"}
        self.assertEqual(check.channel_problems(real, 0, cases, "release", names, asked), [])
        copy = {"CFBundleIdentifier": "app.fabric.mac.acceptance.shared", "CFBundleDisplayName": "Fabric Tests",
                "FabricBuildChannel": "tests"}
        problems = check.channel_problems(copy, 2, cases, "release", names, asked)
        self.assertEqual(len(problems), 4, problems)
        self.assertIn("not the release channel's app.fabric.mac", problems[0])
        self.assertIn("compiled as the tests channel", problems[1])
        self.assertEqual(check.channel_problems(real, 1, cases, "release", names, asked),
                         ["the executable was compiled as the development channel"])
        self.assertIn("cannot be read", check.channel_problems(real, None, cases, "release", names, asked)[0])

    def test_an_executable_that_cannot_be_read_fails_the_check(self) -> None:
        before = len(check.failures)
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed):
            check.check_debug_only(self.root / "Missing.app")
        self.assertEqual(check.failures[before:], ["no debug-only code in the executable"])
        self.assertIn("FAIL no debug-only code in the executable: the executable could not be read", printed.getvalue())
        del check.failures[before:]


if __name__ == "__main__":
    unittest.main()
