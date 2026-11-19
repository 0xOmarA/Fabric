"""The runner's limiter jobs carry the label prefix FABRIC_ACCEPTANCE_LABEL names (kit.job_label): "OWNER rows" puts a
row's build and its row place in the lane the machine gives the owner's work (2026-11-18); without it the label is as
before.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_job_label.py
"""

from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402


class JobLabel(unittest.TestCase):
    def test_the_prefix_leads_the_label(self) -> None:
        with mock.patch.dict(os.environ, {"FABRIC_ACCEPTANCE_LABEL": "OWNER rows"}):
            self.assertEqual(kit.job_label("acceptance-bundle"), "OWNER rows acceptance-bundle")

    def test_without_a_prefix_the_label_is_as_before(self) -> None:
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("FABRIC_ACCEPTANCE_LABEL", None)
            self.assertEqual(kit.job_label("acceptance B49 instance 155"), "acceptance B49 instance 155")


if __name__ == "__main__":
    unittest.main()
