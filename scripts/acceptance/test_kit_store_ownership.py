"""The runner's outside check of who owns an account store (kit.store_ownership, which kit.Row.store_writers and rows L3
and F6 read): real processes hold the files as Fabric's would, and the check names the owner, reports the descriptor
SQLite parks for a closed writer connection and a process waiting for the lock as evidence, and fails on writer
connections in two processes and on a writer connection outside owner.lock. Each process is a Python child that
holds its files until its standard input closes; no signal is sent to anything.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_store_ownership.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402

HOLDER = r"""
import fcntl, os, sqlite3, sys
store, role = sys.argv[1], sys.argv[2]
lock = os.path.join(os.path.dirname(store), "owner.lock")
held = []
if role in ("owner", "waiter", "second"):
    descriptor = os.open(lock, os.O_RDWR | os.O_CREAT, 0o600)
    if role == "owner":
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
    held.append(descriptor)
if role in ("owner", "second", "outside", "parked"):
    writer = sqlite3.connect(store, timeout=5)
    writer.execute("pragma journal_mode=wal")
    writer.execute("create table if not exists t(x)")
    writer.commit()
    reader = sqlite3.connect(f"file:{store}?mode=ro", uri=True)
    reader.execute("select count(*) from t").fetchall()
    held += [writer, reader]
    if role == "parked":
        writer.close()
print("ready", flush=True)
sys.stdin.read()
"""


class StoreOwnershipCheckTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = Path(tempfile.mkdtemp(prefix="store-ownership-"))
        (self.folder / "accounts" / "a").mkdir(parents=True)
        self.store = self.folder / "accounts" / "a" / "store.sqlite"
        self.children: list = []

    def tearDown(self) -> None:
        for child in self.children:
            child.stdin.close()
            child.wait(10)
            child.stdout.close()
        shutil.rmtree(self.folder, ignore_errors=True)

    def hold(self, role: str) -> int:
        """Starts a child holding the store's files as `role` does and returns its pid once it holds them."""
        child = subprocess.Popen([sys.executable, "-I", "-c", HOLDER, str(self.store), role], stdin=subprocess.PIPE,
                                 stdout=subprocess.PIPE, text=True)
        self.children.append(child)
        self.assertEqual(child.stdout.readline().strip(), "ready")
        return child.pid

    def reading(self) -> kit.StoreOwnership:
        [reading] = kit.store_ownership([self.store])
        return reading

    def test_the_lock_holder_with_a_writer_connection_owns(self) -> None:
        owner = self.hold("owner")
        reading = self.reading()
        self.assertEqual(reading.owner, owner)
        self.assertEqual(set(reading.writers), {owner})
        self.assertEqual(reading.violations, [])

    def test_a_parked_descriptor_and_a_waiter_are_evidence_not_owners(self) -> None:
        owner = self.hold("owner")
        parked = self.hold("parked")
        waiter = self.hold("waiter")
        reading = self.reading()
        self.assertEqual(reading.owner, owner)
        self.assertEqual(set(reading.parked), {parked})
        self.assertEqual(set(reading.writers), {owner})
        self.assertIn(waiter, reading.lock_open)
        self.assertEqual(reading.violations, [])
        self.assertIn(f"a parked descriptor of a closed connection in {parked}", reading.evidence())
        self.assertIn(f"waiting for it) in {waiter}", reading.evidence())

    def test_writer_connections_in_two_lock_holders_fail(self) -> None:
        owner = self.hold("owner")
        second = self.hold("second")
        reading = self.reading()
        self.assertIsNone(reading.owner)
        self.assertEqual(set(reading.writers), {owner, second})
        self.assertEqual(len(reading.violations), 1)
        self.assertIn("writer connections in two processes at once", reading.violations[0])

    def test_a_writer_connection_outside_the_lock_fails(self) -> None:
        outside = self.hold("outside")
        reading = self.reading()
        self.assertIsNone(reading.owner)
        self.assertEqual(len(reading.violations), 1)
        self.assertTrue(reading.violations[0].startswith(f"a writer connection in {outside} "))
        self.assertTrue(reading.violations[0].endswith(", which does not have owner.lock open"))

    def test_no_process_no_owner(self) -> None:
        reading = self.reading()
        self.assertIsNone(reading.owner)
        self.assertEqual((reading.writers, reading.parked, reading.lock_open, reading.violations), ({}, {}, {}, []))


if __name__ == "__main__":
    unittest.main()
