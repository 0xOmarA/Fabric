"""The nio peer host: one Python process that hosts many matrix-nio peers (ES 1.13.2).

A test process starts one host and opens every nio peer it needs on it, instead of one interpreter per peer
(``PeerHost.swift``). Each peer is a ``peer.Peer``: its own nio client, its own store folder, its own command
table. Every request names the peer it is for, and every answer and event names the peer it comes from:

    -> {"id": 1, "peer": "p3", "cmd": "open_peer", "args": {"extensions": ["/path/to/Tests/Peers/EI"]}}
    <- {"id": 1, "peer": "p3", "ok": true, "result": {"pid": 4242, "store": "...", "loaded": ["..."], ...}}
    -> {"id": 2, "peer": "p3", "cmd": "login", "args": {...}}
    <- {"event": "room_message", "peer": "p3", "data": {...}}
    -> {"id": 9, "peer": "p3", "cmd": "close_peer"}
    <- {"id": 9, "peer": "p3", "ok": true, "result": {}}

Host commands:

- ``open_peer {extensions?}``: opens the peer named by the line, with a fresh store folder below the host's own
  scratch folder, and registers the extension modules (``ext_*.py``) of the named folders on it. Each module is
  loaded once per host, the first time a peer names its folder (``loaded`` lists the modules this open loaded);
  later peers reuse it. Answers the host's process id, the store folder, ``loaded``, and the bytecode cache
  folder (``pycache_prefix``).
- ``close_peer``: cancels the peer's commands in flight (they are never answered), stops its sync loop, closes
  its client, deletes its store folder and answers; the name can then be opened again.

Every other command goes to the peer (``peer.py``). A line for a peer that is not open is answered with kind
``unknown_peer``; a line that is not a command is answered with kind ``bad_request`` and no peer.

Commands of one peer, and of different peers, run concurrently on the host's one event loop, so no command
blocks another. The host exits when its standard input closes (the lifeline of the harness: a test process that
dies takes its host with it), after closing every peer. Logs go to standard error, prefixed with the peer.
"""

import asyncio
import importlib.util
import json
import logging
import os
import shutil
import sys
import tempfile
from pathlib import Path

from peer import Peer, PeerError, describe_failure

LOG = logging.getLogger("nio-peer-host")
HERE = Path(__file__).resolve().parent


def emit(message):
    """Writes one output line: an answer or an event."""
    sys.stdout.write(json.dumps(message, separators=(",", ":"), default=str) + "\n")
    sys.stdout.flush()


class PeerHost:
    """The open peers, the extension modules loaded so far, and the commands in flight per peer."""

    def __init__(self, scratch):
        self.scratch = scratch
        self.peers = {}
        self.modules = {}
        self.in_flight = {}

    def extension_modules(self, folders):
        """The ``ext_*.py`` modules of ``folders`` in order, each executed once per host; and the paths loaded now."""
        modules = []
        loaded = []
        for folder in folders:
            for path in sorted(Path(folder).resolve().glob("ext_*.py")):
                module = self.modules.get(path)
                if module is None:
                    spec = importlib.util.spec_from_file_location(path.stem, path)
                    module = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(module)
                    self.modules[path] = module
                    loaded.append(str(path))
                modules.append(module)
        return modules, loaded

    def open_peer(self, name, args):
        """Opens peer ``name`` with its own store folder and the extensions of ``args.extensions``."""
        if name in self.peers:
            raise PeerError("peer_exists", f"peer {name!r} is already open")
        modules, loaded = self.extension_modules([HERE, *args.get("extensions", [])])
        store = tempfile.mkdtemp(prefix="store-", dir=self.scratch)
        peer = Peer(name, store, emit)
        try:
            for module in modules:
                module.register(peer)
        except BaseException:
            shutil.rmtree(store, ignore_errors=True)
            raise
        self.peers[name] = peer
        self.in_flight[name] = set()
        return {"pid": os.getpid(), "store": store, "loaded": loaded, "pycache_prefix": sys.pycache_prefix}

    async def close_peer(self, name):
        """Closes peer ``name``: its commands in flight are cancelled, its client closed, its store deleted."""
        peer = self.peers.pop(name, None)
        if peer is None:
            raise PeerError("unknown_peer", f"no open peer {name!r}")
        tasks = self.in_flight.pop(name, set())
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
        try:
            await peer.close()
        finally:
            shutil.rmtree(peer.store_directory, ignore_errors=True)
        return {}

    async def close_all(self):
        """Closes every open peer, at the end of the input."""
        for name in list(self.peers):
            try:
                await self.close_peer(name)
            except Exception:  # one peer that fails to close never keeps the others open
                LOG.exception("closing %s failed", name)

    async def handle(self, identifier, name, command, args):
        """Runs ``command`` of peer ``name`` and writes its answer."""
        try:
            if command == "close_peer":
                result = await self.close_peer(name)
            else:
                peer = self.peers.get(name)
                if peer is None:
                    raise PeerError("unknown_peer", f"no open peer {name!r}")
                result = await peer.call(command, args)
            emit({"id": identifier, "peer": name, "ok": True, "result": result})
        except asyncio.CancelledError:
            raise
        except Exception as error:  # reported to the harness; one bad command never stops the host
            if not isinstance(error, PeerError):
                LOG.exception("[%s] %s failed", name, command)
            emit({"id": identifier, "peer": name, "ok": False, "error": describe_failure(error)})

    def dispatch(self, message):
        """Starts the command of one input line; ``open_peer`` runs at once, so a peer is open before its next line."""
        identifier = message.get("id")
        name = message["peer"]
        command = message["cmd"]
        args = message.get("args") or {}
        if command == "open_peer":
            try:
                result = self.open_peer(name, args)
                emit({"id": identifier, "peer": name, "ok": True, "result": result})
            except Exception as error:  # a module that fails to load fails this open only
                LOG.exception("[%s] open_peer failed", name)
                emit({"id": identifier, "peer": name, "ok": False, "error": describe_failure(error)})
            return
        task = asyncio.create_task(self.handle(identifier, name, command, args))
        tasks = self.in_flight.get(name)
        if tasks is not None and command != "close_peer":
            tasks.add(task)
            task.add_done_callback(tasks.discard)


async def serve(host):
    """Reads command lines until standard input ends, then closes every peer."""
    reader = asyncio.StreamReader(limit=1024**3)
    loop = asyncio.get_running_loop()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    while True:
        line = await reader.readline()
        if not line:
            break
        try:
            message = json.loads(line)
            if not isinstance(message["peer"], str) or not isinstance(message["cmd"], str):
                raise TypeError("peer and cmd must be strings")
        except (ValueError, KeyError, TypeError):
            emit({"id": None, "ok": False, "error": {"kind": "bad_request", "message": "not a command line"}})
            continue
        host.dispatch(message)
    await host.close_all()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    with tempfile.TemporaryDirectory(prefix="nio-peers-") as scratch:
        asyncio.run(serve(PeerHost(scratch)))


if __name__ == "__main__":
    main()
