"""The run's search engine: every launch of a run that names one asks for it, a run that names none leaves the copy's
shipped choice, and a name no engine has refuses the run."""
import types
import unittest
from pathlib import Path
from unittest import mock

import kit
import run


class SearchEngine(unittest.TestCase):
    """`run.py --search-engine` and `ACCEPTANCE_SEARCH_ENGINE` reach every launch as `FABRIC_SUITE_SEARCH_ENGINE`."""

    @staticmethod
    def row() -> kit.Row:
        row = kit.Row.__new__(kit.Row)
        row.root = Path("/private/tmp/fabric-acceptance/7/H1/root")
        row.keychain_run = "acceptance-7"
        row.instance = types.SimpleNamespace(label="app.fabric.acceptance.7.agent", launchd=None)
        return row

    def test_the_engine_is_in_every_launch_environment_only_when_the_run_names_one(self) -> None:
        with mock.patch.object(kit, "SEARCH_ENGINE", None):
            self.assertNotIn("FABRIC_SUITE_SEARCH_ENGINE", self.row().launch_environment("timer", kit.DEFAULT_ATTENTION, False))
        with mock.patch.object(kit, "SEARCH_ENGINE", "search-file"):
            env = self.row().launch_environment("timer", kit.DEFAULT_ATTENTION, False)
            self.assertEqual(env["FABRIC_SUITE_SEARCH_ENGINE"], "search-file")

    def test_the_flag_wins_over_the_environment_and_neither_means_the_shipped_choice(self) -> None:
        self.assertEqual(run.search_engine("search-file", {}), "search-file")
        self.assertEqual(run.search_engine(None, {"ACCEPTANCE_SEARCH_ENGINE": "search-file"}), "search-file")
        self.assertEqual(run.search_engine("blind-index", {"ACCEPTANCE_SEARCH_ENGINE": "search-file"}), "blind-index")
        self.assertIsNone(run.search_engine(None, {}))
        self.assertIsNone(run.search_engine(None, {"ACCEPTANCE_SEARCH_ENGINE": ""}))

    def test_a_name_no_engine_has_refuses_the_run_and_says_where_it_came_from(self) -> None:
        with self.assertRaisesRegex(ValueError, "--search-engine takes blind-index or search-file, not 'searchfile'"):
            run.search_engine("searchfile", {})
        with self.assertRaisesRegex(ValueError, "ACCEPTANCE_SEARCH_ENGINE takes"):
            run.search_engine(None, {"ACCEPTANCE_SEARCH_ENGINE": "new"})

    def test_the_engines_are_the_apps_raw_values(self) -> None:
        swift = (Path(__file__).resolve().parents[2] / "Sources/FabricSearch/Seam/SearchEngineChoice.swift").read_text()
        for engine in kit.SEARCH_ENGINES:
            self.assertIn(f'= "{engine}"', swift)
        self.assertIn(f'variable = "{kit.SEARCH_ENGINE_VARIABLE}"', swift)


if __name__ == "__main__":
    unittest.main()
