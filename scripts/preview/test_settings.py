"""The settings scan of scripts/preview/check.py (settings.py): every setting the app's code can be given is found and
classified, and one that is not fails by name.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/preview -p test_settings.py
"""

from __future__ import annotations

import shutil
import tempfile
import unittest
from pathlib import Path
from typing import Dict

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


if __name__ == "__main__":
    unittest.main()
