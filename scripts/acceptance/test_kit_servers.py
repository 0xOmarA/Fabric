"""The runner's homeservers (kit.Server for tuwunel, kit.SynapseServer): a row's `stop()` then `start()` restarts the
server with its state, a fresh server starts empty, a start never leaves two servers on one database or talks to a
server it did not start, and the Synapse that builds the template runs inside the row's folder, where the runner's guard
ends it. On 2026-11-13 row C1 run with `--server synapse` stopped in its retry part: the second start cloned the template
over the row's database and failed with FileExistsError on `db`.

No real server runs here: Popen, the readiness wait, the port's listener and Synapse's admin API are stand-ins that
record what the backend asked for, so each check runs in milliseconds. scripts/acceptance/test_kit_servers.py is run by
FabricToolingTests (AcceptanceServerRestartCheckTests), which pins the number of checks.

Run: /usr/bin/python3 -I -B -m unittest discover -s scripts/acceptance -p test_kit_servers.py
"""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any, List, Optional
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import kit  # noqa: E402
import matrix  # noqa: E402


class FakeProcess:
    """A started server as the backend sees it through Popen: running until terminated or killed."""

    next_pid = 900_000

    def __init__(self, command: List[str], **_: Any):
        FakeProcess.next_pid += 1
        self.pid = FakeProcess.next_pid
        self.command = command
        self.returncode: Optional[int] = None
        self.signals: List[str] = []

    def poll(self) -> Optional[int]:
        return self.returncode

    def terminate(self) -> None:
        self.signals.append("TERM")
        self.returncode = -15

    def kill(self) -> None:
        self.signals.append("KILL")
        self.returncode = -9

    def wait(self, timeout: Optional[float] = None) -> int:
        return self.returncode if self.returncode is not None else 0


class Servers(unittest.TestCase):
    """A row folder in a temporary directory, a template with a marked database, and the stand-ins."""

    def setUp(self) -> None:
        self.base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-servers-", dir="/private/tmp")))
        self.folder = self.base / "row" / "server0"
        self.template = self.base / "template"
        (self.template / "db").mkdir(parents=True)
        (self.template / "db" / "homeserver.db").write_text("template schema")
        self.processes: List[FakeProcess] = []
        self.listener: Optional[int] = None
        self.admin_calls: List[str] = []
        self.template_work: List[Path] = []
        python = self.base / "python"
        python.write_text("")
        python.chmod(0o755)

        def popen(command: List[str], **kwargs: Any) -> FakeProcess:
            process = FakeProcess(command, **kwargs)
            log = kwargs.get("stdout")
            if log is not None and hasattr(log, "write"):
                log.write(f"started {process.pid}\n")
                log.flush()
            self.processes.append(process)
            return process

        def template(work: Path) -> Path:
            self.template_work.append(work)
            return self.template

        def register_shared_secret(base: str, localpart: str, password: str, secret: str, admin: bool = False) -> Any:
            self.admin_calls.append(f"register {localpart}")
            return matrix.User(base, f"@{localpart}:localhost", password, "token-" + localpart, "DEVICE")

        def request(base: str, method: str, path: str, token: Any = None, body: Any = None, **_: Any) -> Any:
            self.admin_calls.append(f"{method} {path}")
            return {}

        patches = [
            mock.patch.object(kit.subprocess, "Popen", popen),
            mock.patch.object(kit, "SYNAPSE_PYTHON", python),
            mock.patch.object(kit, "synapse_template", template),
            mock.patch.object(kit, "listens", lambda pid, port: pid == self.current_listener()),
            mock.patch.object(kit.matrix, "wait_until_up", lambda url, timeout: None),
            mock.patch.object(kit.matrix, "register_shared_secret", register_shared_secret),
            mock.patch.object(kit.matrix, "request", request),
        ]
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def tearDown(self) -> None:
        shutil.rmtree(self.base, ignore_errors=True)

    def current_listener(self) -> int:
        """The pid holding the port: the latest process the backend started, unless a check put another there."""
        if self.listener is not None:
            return self.listener
        return self.processes[-1].pid if self.processes else 0

    def synapse(self) -> kit.SynapseServer:
        return kit.SynapseServer(self.folder, 18_999)


class SynapseRestart(Servers):
    def test_a_restart_keeps_the_database_media_configuration_and_log(self) -> None:
        server = self.synapse().start()
        (self.folder / "db" / "homeserver.db").write_text("rooms and users of the row")
        (self.folder / "media" / "upload").write_text("bytes of an upload")
        config = (self.folder / "homeserver.json").read_text()
        server.stop()

        server.start()

        self.assertEqual((self.folder / "db" / "homeserver.db").read_text(), "rooms and users of the row")
        self.assertEqual((self.folder / "media" / "upload").read_text(), "bytes of an upload")
        self.assertEqual((self.folder / "homeserver.json").read_text(), config)
        self.assertIn(f"-c {self.folder / 'homeserver.json'}", " ".join(self.processes[-1].command))
        self.assertEqual((self.folder / "synapse.log").read_text().count("started"), 2)

    def test_a_restart_registers_no_admin_and_no_registration_token_again(self) -> None:
        server = self.synapse().start()
        server.stop()

        server.start()

        self.assertEqual(self.admin_calls, ["register acceptance-admin", "POST /_synapse/admin/v1/registration_tokens/new"])
        self.assertEqual(len(self.template_work), 1)

    def test_a_first_start_on_a_folder_holding_a_database_starts_empty(self) -> None:
        (self.folder / "db").mkdir(parents=True)
        (self.folder / "db" / "homeserver.db").write_text("an earlier run's rooms")
        (self.folder / "media").mkdir()
        (self.folder / "media" / "old").write_text("an earlier run's upload")

        self.synapse().start()

        self.assertEqual((self.folder / "db" / "homeserver.db").read_text(), "template schema")
        self.assertEqual(list((self.folder / "media").iterdir()), [])

    def test_a_start_while_running_ends_the_servers_own_process_first(self) -> None:
        server = self.synapse().start()
        first = self.processes[0]

        server.start()

        self.assertEqual(first.signals, ["TERM"])
        self.assertEqual(len(self.processes), 2)
        self.assertIsNone(self.processes[1].poll())

    def test_a_port_held_by_another_process_refuses_the_start_and_ends_only_its_own(self) -> None:
        server = self.synapse().start()
        server.stop()
        self.listener = 4242

        with self.assertRaises(kit.SetupError) as refused:
            server.start()

        self.assertIn("another process holds the port", str(refused.exception))
        self.assertEqual(self.processes[-1].signals, ["TERM"])

    def test_a_port_check_that_cannot_answer_in_time_leaves_the_start_to_the_process(self) -> None:
        with mock.patch.object(kit, "listens", lambda pid, port: None):
            server = self.synapse().start()

        self.assertIsNone(server.process.poll())
        self.assertTrue(server.started)

    def test_the_template_is_built_inside_the_rows_folder(self) -> None:
        self.synapse().start()

        self.assertEqual(self.template_work, [self.folder / "template-build"])


class RestartWithChanges(Servers):
    """`restart(changes)`: the server comes back on its own state with changed configuration, in each server's own
    words, and `log_text()` reads its own log (row A5's token lifetimes on either server)."""

    def test_a_synapse_restart_with_changes_writes_them_to_its_second_configuration_and_keeps_its_state(self) -> None:
        server = self.synapse().start()
        (self.folder / "db" / "homeserver.db").write_text("rooms and users of the row")
        secret = server.secret

        server.restart(["refreshable_access_token_lifetime: 40s", "refresh_token_lifetime: 2s"])
        server.restart(["refresh_token_lifetime: 1d"])

        extra = (self.folder / "extra.yaml").read_text().splitlines()
        self.assertEqual(extra, ["refreshable_access_token_lifetime: 40s", "refresh_token_lifetime: 1d"])
        self.assertIn(f"-c {self.folder / 'extra.yaml'}", " ".join(self.processes[-1].command))
        self.assertEqual((self.folder / "db" / "homeserver.db").read_text(), "rooms and users of the row")
        self.assertEqual(server.secret, secret)
        self.assertEqual(self.admin_calls, ["register acceptance-admin", "POST /_synapse/admin/v1/registration_tokens/new"])
        self.assertEqual([p.signals for p in self.processes], [["TERM"], ["TERM"], []])

    def test_a_tuwunel_restart_with_changes_replaces_each_key_once_and_keeps_its_state(self) -> None:
        with mock.patch.object(kit, "TUWUNEL", self.base / "tuwunel"):
            server = kit.Server(self.folder, 18_998).start()
            (self.folder / "db").mkdir()
            (self.folder / "db" / "CURRENT").write_text("rocksdb of the row")

            server.restart(['log = "info"', "access_token_ttl = 40"])
            server.restart(["access_token_ttl = 86400"])

        config = (self.folder / "tuwunel.toml").read_text().splitlines()
        self.assertEqual([line for line in config if line.startswith("log =")], ['log = "info"'])
        self.assertEqual([line for line in config if line.startswith("access_token_ttl")], ["access_token_ttl = 86400"])
        self.assertEqual((self.folder / "db" / "CURRENT").read_text(), "rocksdb of the row")
        self.assertEqual(server.log_text().count("started"), 3)

    def test_log_text_reads_each_servers_own_log(self) -> None:
        tuwunel = kit.Server(self.base / "tuwunel-server", 18_997)
        synapse = self.synapse()
        before = (tuwunel.log_text(), synapse.log_text())

        with mock.patch.object(kit, "TUWUNEL", self.base / "tuwunel"):
            tuwunel.start()
        synapse.start()

        self.assertEqual(before, ("", ""))
        self.assertEqual(tuwunel.log_text(), (self.base / "tuwunel-server" / "tuwunel.log").read_text())
        self.assertEqual(synapse.log_text(), (self.folder / "synapse.log").read_text())
        self.assertIn("started", synapse.log_text())


class TemplateBuild(unittest.TestCase):
    """The template's own build: its Synapse is started on a configuration inside `work`, the row's folder, so
    `instance_synapse` takes it as the row's, and the finished template lands in the tools' cache."""

    def test_the_build_runs_in_the_work_folder_and_lands_in_the_cache(self) -> None:
        base = Path(os.path.realpath(tempfile.mkdtemp(prefix="kit-template-", dir="/private/tmp")))
        self.addCleanup(shutil.rmtree, base, True)
        tools = base / "tools"
        site = tools / "synapse" / "venv" / "lib" / "python3.13" / "site-packages" / "synapse"
        site.mkdir(parents=True)
        (site / "__init__.py").write_text("")
        work = base / "fabric-acceptance" / "7" / "C1" / "server0" / "template-build"
        started: List[List[str]] = []

        def popen(command: List[str], **_: Any) -> FakeProcess:
            started.append(command)
            return FakeProcess(command)

        with mock.patch.object(kit, "TOOLS", tools), \
                mock.patch.object(kit, "SYNAPSE_PYTHON", tools / "synapse" / "venv" / "bin" / "python"), \
                mock.patch.object(kit.subprocess, "Popen", popen), \
                mock.patch.object(kit.matrix, "wait_until_up", lambda url, timeout: None):
            folder = kit.synapse_template(work)

        config = started[0][started[0].index("-c") + 1]
        self.assertTrue(config.startswith(str(work) + "/"), config)
        self.assertTrue((folder / "ready").exists())
        self.assertTrue((folder / "db" / "signing.key").exists())
        self.assertFalse(work.exists())
        self.assertEqual(folder.parent, tools / "cache" / "synapse-templates")


class TuwunelRestart(Servers):
    def test_a_restart_keeps_the_database_folder_and_continues_the_log(self) -> None:
        with mock.patch.object(kit, "TUWUNEL", self.base / "tuwunel"):
            server = kit.Server(self.folder, 18_998).start()
            (self.folder / "db").mkdir()
            (self.folder / "db" / "CURRENT").write_text("rocksdb of the row")
            server.stop()

            server.start()

        self.assertEqual((self.folder / "db" / "CURRENT").read_text(), "rocksdb of the row")
        self.assertEqual((self.folder / "tuwunel.log").read_text().count("started"), 2)
        self.assertIn(f'database_path = "{self.folder / "db"}"', (self.folder / "tuwunel.toml").read_text())


if __name__ == "__main__":
    unittest.main()
