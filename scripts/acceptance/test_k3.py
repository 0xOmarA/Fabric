"""Row K3's reading of the limiter's records: the newest check holding every suite and the lint, each passed."""

import unittest

import rows_k3_k5 as k3


def record(ident, label, seconds, exit_code=0):
    return {"id": ident, "label": label, "started": 1000.0, "ended": 1000.0 + seconds, "exit": exit_code}


def check(commit, start, exit_code=0, skip=()):
    hour = int(start)
    return [record(f"1115-{hour:02d}{index:02d}00-aaaa", f"merge check {commit}: {part}", 10 * (index + 1),
                   exit_code if part == "design" else 0)
            for index, part in enumerate(k3.SUITES + ("lint",)) if part not in skip]


class K3Tests(unittest.TestCase):
    def test_the_newest_check_with_every_suite_and_the_lint_passed_is_taken(self) -> None:
        records = check("aaaaaaa11", 10) + check("bbbbbbb22", 12)

        commit, parts = k3.newest_complete(records)

        self.assertEqual(commit, "bbbbbbb22")
        self.assertEqual(sum(parts[s].seconds for s in k3.SUITES), sum(10 * (i + 1) for i in range(len(k3.SUITES))))
        self.assertEqual(parts["lint"].seconds, 10 * (len(k3.SUITES) + 1))

    def test_a_check_with_a_failed_or_missing_suite_is_not_a_full_run(self) -> None:
        records = check("aaaaaaa11", 10) + check("bbbbbbb22", 12, exit_code=1) + check("ccccccc33", 14, skip=("gui",))

        commit, _ = k3.newest_complete(records)

        self.assertEqual(commit, "aaaaaaa11")
        self.assertIsNone(k3.newest_complete(check("bbbbbbb22", 12, exit_code=1)))

    def test_the_budgets_come_from_the_repository(self) -> None:
        limits = k3.budgets()
        self.assertEqual((limits["all"], limits["lint"]), (600.0, 30.0))


if __name__ == "__main__":
    unittest.main()
