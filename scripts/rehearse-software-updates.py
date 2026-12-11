#!/usr/bin/env python3
"""Run an A-to-B update on an isolated Fabric Tests bundle and launchd job.

Run through the repository test queue. This uses the normal gui-suite assembler,
an anonymous-release fixture and a private DMG. The GUI is launched hidden.
"""
import argparse
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import signal
import sqlite3
import subprocess
import sys
import threading
import time
import uuid
from urllib.parse import urlsplit

REPO = Path(__file__).resolve().parent.parent
AGENT_ARGUMENT = "--fabric-role=agent"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def info(bundle):
    with (bundle / "Contents/Info.plist").open("rb") as source:
        return plistlib.load(source)


def build(root, identity, version, number, scratch, rebuild):
    recipe = root / f"identity-{number}.plist"
    with (REPO / "Packaging/Identity.plist").open("rb") as source:
        plist = plistlib.load(source)
    plist["ShortVersion"] = version
    plist["BuildNumber"] = str(number)
    plist["Bundles"]["tests"]["BundleIdentifier"] = identity
    with recipe.open("wb") as out:
        plistlib.dump(plist, out)
    output = root / f"Build-{number}"
    command = [
        REPO / "scripts/bundle.sh", "assemble", "--suite", "gui", "--configuration", "debug",
        "--identity-plist", recipe, "--scratch-path", scratch, "--output", output,
    ]
    if not rebuild:
        command.append("--skip-build")
    run(*command, cwd=REPO)
    bundle = output / "Fabric.app"
    assert info(bundle)["CFBundleIdentifier"] == identity
    assert info(bundle)["CFBundleShortVersionString"] == version
    return bundle


def wait_for(description, check, timeout=70):
    limit = time.monotonic() + timeout
    while time.monotonic() < limit:
        try:
            if result := check():
                return result
        except (OSError, ValueError):
            pass
        time.sleep(0.1)
    raise TimeoutError(description)


def read(root, name):
    return json.loads((root / f"{name}.json").read_text())


def ready(root, role, stamp):
    state = read(root, role)
    if state["ready"] and state["stamp"] == stamp:
        os.kill(state["process"], 0)
        return state


def attest_worker(data, state):
    with sqlite3.connect((data / "agent.sqlite").as_uri() + "?mode=ro", uri=True) as db:
        row = db.execute("SELECT lower(hex(build_id)), lower(hex(disk_build_id)), pid, phase FROM agent_status").fetchone()
    return row is not None and row[:3] == (state["stamp"], state["stamp"], state["process"]) and row[3] not in (1, 6)


def attest_registration(data, stamp, target):
    with sqlite3.connect((data / "registry.sqlite").as_uri() + "?mode=ro", uri=True) as db:
        row = db.execute("SELECT lower(hex(build_id)), app_path FROM agent_registration").fetchone()
    return row is not None and row[0] == stamp and Path(row[1]).resolve() == target.resolve()


def frontmost_is(pid):
    front = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, check=False).stdout.strip()
    if not front:
        return False
    details = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "pid", front],
                             capture_output=True, text=True, check=False).stdout.strip()
    return details.split("=")[-1].strip() == str(pid)


def open_gui(bundle, environment):
    args = [arg for key, value in environment.items() for arg in ("--env", f"{key}={value}")]
    suite_args = [line for line in (REPO / "scripts/suite-launch-arguments").read_text().splitlines()
                  if line and not line.startswith("#")]
    run("/usr/bin/open", "-g", "-j", "-n", *args, bundle, "--args", *suite_args, "--no-agent-registration")


def set_preferences(root, program, install_environment, log, **changes):
    path = root / "change-preferences.json"
    path.write_text(json.dumps(changes))
    path.chmod(0o600)
    run(program, AGENT_ARGUMENT, env=dict(install_environment, FABRIC_UPDATE_REHEARSAL_MODE="preferences"),
        stdout=log, stderr=log)
    path.unlink()


def publish(root, candidate, version, releases="https://github.com/0xOmarA/Fabric/releases"):
    destination = root / "Candidate.dmg"
    run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", candidate.parent, "-format", "UDZO", "-fs", "HFS+", destination)
    destination.chmod(0o600)
    with destination.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    hardware = "arm64" if subprocess.run(
        ["/usr/sbin/sysctl", "-n", "hw.optional.arm64"], capture_output=True, text=True, check=False
    ).stdout.strip() == "1" else "x86_64"
    name = f"Fabric-{version}-macos-{hardware}.dmg"
    tag = f"v{version}"
    fixture = {
        "id": 2, "draft": False, "prerelease": False, "tag_name": tag, "body": "Local rehearsal.",
        "assets": [{"id": 4, "state": "uploaded", "name": name, "size": destination.stat().st_size,
                    "digest": f"sha256:{digest}", "browser_download_url":
                    f"{releases}/download/{tag}/{name}"}],
    }
    temporary = root / "Latest.pending"
    temporary.write_text(json.dumps(fixture))
    temporary.replace(root / "Latest.json")


def release_server(root, show_progress=False):
    """Serve Latest and the DMG over real HTTP to the isolated test identity."""
    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            if not (root / "Latest.json").exists():
                self.send_error(404)
                return
            if self.path == "/repos/0xOmarA/Fabric/releases/latest":
                body = (root / "Latest.json").read_bytes()
                etag = '"' + hashlib.sha256(body).hexdigest() + '"'
                if self.headers.get("If-None-Match") == etag:
                    self.send_response(304)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("ETag", etag)
                self.end_headers()
                self.wfile.write(body)
                return
            asset = read(root, "Latest")["assets"][0]
            if self.path != urlsplit(asset["browser_download_url"]).path:
                self.send_error(404)
                return
            image = root / "Candidate.dmg"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(image.stat().st_size))
            self.end_headers()
            with image.open("rb") as source:
                for block in iter(lambda: source.read(256 * 1024), b""):
                    self.wfile.write(block)
                    if show_progress:
                        time.sleep(0.015)

        def log_message(self, message, *args):
            with (root / "feed.log").open("a") as log:
                print(message % args, file=log)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_port}"


def set_idle(root, seconds):
    temporary = root / "activity.pending"
    temporary.write_text(json.dumps({"idleSeconds": seconds}))
    temporary.replace(root / "activity.json")


def verify_precommit_cancellation(root, program, environment, log, target, stamp_a, app_a):
    journal = root / ".Fabric.Update"
    pause = root / "revalidate-paused.json"
    hold = root / "hold-latest"

    def pause_at_commit():
        transaction = wait_for("the drained GUI waiting for fresh Latest", lambda: read(root, "revalidate-paused"))
        saved = read(journal, "transaction")
        assert saved["id"] == transaction and saved["phase"] == "draining"
        assert read(root, "app-drained")["transaction"] == transaction
        return transaction

    def restored(transaction, prior_app):
        wait_for("the uncommitted transaction aborts",
                 lambda: (saved := read(journal, "transaction"))["id"] == transaction and saved["phase"] == "aborted")
        assert info(target)["FabricBuildID"] == stamp_a
        assert not (root / "probe.json").exists()
        return wait_for("A resumes after the cancelled drain",
                        lambda: (app := ready(root, "app", stamp_a)) and app["process"] != prior_app["process"] and app)

    transaction = pause_at_commit()
    set_preferences(root, program, environment, log, installs=False)
    hold.unlink()
    app_a = restored(transaction, app_a)
    print("Disabling automatic installation after drain kept A and restored its GUI.", flush=True)

    pause.unlink()
    hold.touch()
    set_preferences(root, program, environment, log, installs=True)
    transaction = pause_at_commit()
    (root / "Latest.json").unlink()
    hold.unlink()
    restored(transaction, app_a)
    print("Withdrawing Latest after drain kept A and restored its GUI.", flush=True)


def stop_fixture_process(record, executable):
    if record.is_file():
        pid = json.loads(record.read_text())["process"]
        process = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "command="], text=True, capture_output=True)
        if process.stdout.strip().startswith(str(executable)):
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("role", choices=["gui", "worker"])
    parser.add_argument("--scratch-path", required=True, type=Path)
    parser.add_argument("--skip-build", action="store_true", help="use existing Fabric and FabricMCPBridge build products")
    parser.add_argument("--http", action="store_true", help="use normal role scheduling and a GitHub-shaped loopback HTTP feed")
    manual = parser.add_mutually_exclusive_group()
    manual.add_argument("--manual-from-rail", action="store_true", help="install using the rail and capture download progress")
    manual.add_argument("--manual-from-settings", action="store_true", help="install from the GUI's open Software Updates pane")
    parser.add_argument("--tamper", action="store_true", help="offer a digest-correct DMG whose bundle seal was broken")
    parser.add_argument("--precommit-cancellation", action="store_true", help="exercise live opt-out and withdrawal after GUI drain")
    parser.add_argument("--exercise-preferences", action="store_true", help="verify disabled and check-only preferences before installing")
    parser.add_argument("--disabled-worker", action="store_true", help="check that a disabled fixture job stays disabled")
    parser.add_argument("--interrupt-exchange", action="store_true", help="stop the fixture coordinator after swap and recover in B")
    parser.add_argument("--axdrive", type=Path, help="use the in-app driver to verify account continuity")
    parser.add_argument("--tuwunel", type=Path, help="start a private loopback homeserver for the account rehearsal")
    options = parser.parse_args()
    if bool(options.axdrive) != bool(options.tuwunel):
        parser.error("account continuity needs both --axdrive and --tuwunel")
    if options.disabled_worker and options.role != "gui":
        parser.error("the disabled-worker rehearsal needs the GUI to be running")
    if options.precommit_cancellation and (not options.disabled_worker or options.interrupt_exchange or options.exercise_preferences):
        parser.error("precommit cancellation needs a GUI with its worker disabled and no other fault enabled")
    if options.http and (options.precommit_cancellation or options.interrupt_exchange):
        parser.error("the legacy fault-injection modes run separately from HTTP scheduling")
    if options.tamper and (not options.http or options.role != "gui"):
        parser.error("tampering requires scheduled GUI updates over HTTP")
    manual_install = options.manual_from_settings or options.manual_from_rail
    if manual_install and (
        options.role != "gui" or not options.http or not options.axdrive or options.tamper
    ):
        parser.error("manual installation requires a GUI, the HTTP feed, and account continuity")
    identifier = str(uuid.uuid4())
    root = Path("/private/tmp") / f"fabric-updates-rehearsal-{identifier}"
    root.mkdir(mode=0o700)
    print(f"Evidence: {root}", flush=True)
    data = root / "Data"
    data.mkdir(mode=0o700)
    bundle_id = f"app.fabric.mac.updates.{identifier}"
    label = f"{bundle_id}.agent"
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{label}"
    loaded = False
    disabled = False
    installer = None
    server = None
    a = build(root, bundle_id, "1.9.9", 99, options.scratch_path, not options.skip_build)
    b = build(root, bundle_id, "1.10.0", 100, options.scratch_path, False)
    stamp_a = info(a)["FabricBuildID"]
    stamp_b = info(b)["FabricBuildID"]
    target = root / "Fabric.app"
    a.rename(target)
    program = target / "Contents/MacOS/Fabric"
    environment = {
        "FABRIC_UPDATE_REHEARSAL_ROOT": str(root), "FABRIC_DATA_ROOT": str(data), "FABRIC_KEYCHAIN_RUN": identifier,
        "FABRIC_AGENT_LABEL": label, "FABRIC_WINDOW_SCREEN": "builtin", "FABRIC_SUITE_ATTENTION": "idle",
        "FABRIC_SUITE_FRAMES": "timer", "FABRIC_APP_REPORT": str(root / "app-report.jsonl"),
    }
    account = None
    if options.http:
        server, origin = release_server(root, show_progress=options.manual_from_rail)
        environment["FABRIC_UPDATE_REHEARSAL_FEED"] = origin
        set_idle(root, 0)
    if options.axdrive:
        sys.path.insert(0, str(REPO / "scripts/acceptance"))
        from update_rehearsal_account import AccountRehearsal

        account = AccountRehearsal(root, options.axdrive, options.tuwunel)
        environment["FABRIC_SUITE_DRIVER"] = str(account.socket)
    plist = root / "Job.plist"
    with plist.open("wb") as out:
        plistlib.dump({
            "Label": label, "ProgramArguments": [str(program), AGENT_ARGUMENT],
            "EnvironmentVariables": environment, "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 1,
            "AbandonProcessGroup": True,
            "StandardOutPath": str(root / "worker.log"), "StandardErrorPath": str(root / "worker.error"),
        }, out)
    try:
        with (root / "installer.log").open("w") as log:
            install_environment = dict(os.environ, **environment, FABRIC_UPDATE_REHEARSAL_MODE="coordinate")
            if options.http or options.exercise_preferences:
                set_preferences(root, program, install_environment, log, checks=False)
            else:
                set_preferences(root, program, install_environment, log, installs=True)
            if options.role == "gui" or account:
                open_gui(target, environment)
                app_a = wait_for("A app ready", lambda: ready(root, "app", stamp_a))
                print(f"A app {app_a['process']} {stamp_a}", flush=True)
                assert not frontmost_is(app_a["process"])
                if account:
                    account.seed(app_a["process"])
                    if options.role == "worker":
                        account.close_seed_app(app_a["process"])
                        (root / "app.json").unlink()
                    if not options.disabled_worker:
                        pair_env = dict(os.environ, **environment, FABRIC_UPDATE_REHEARSAL_MODE="pairWorker")
                        run(program, AGENT_ARGUMENT, env=pair_env, stdout=log, stderr=log)
            if options.disabled_worker:
                run("/bin/launchctl", "disable", service)
                disabled = True
            else:
                run("/bin/launchctl", "bootstrap", domain, plist)
                loaded = True
                worker_a = wait_for("A worker ready", lambda: ready(root, "worker", stamp_a))
                worker_ready = time.monotonic()
                print(f"A worker {worker_a['process']} {stamp_a}", flush=True)
            if options.http:
                if options.tamper:
                    metadata = info(b)
                    metadata["NSHumanReadableCopyright"] = "Changed after signing"
                    with (b / "Contents/Info.plist").open("wb") as out:
                        plistlib.dump(metadata, out)
                publish(root, b, "1.10.0", origin + "/releases")
            else:
                publish(root, b, "1.10.0")
            if options.precommit_cancellation:
                (root / "hold-latest").touch()
            if options.interrupt_exchange:
                (root / "hold-probe").touch()
            if not options.http:
                installer = subprocess.Popen([program, AGENT_ARGUMENT], env=install_environment, stdout=log, stderr=log)
            if options.precommit_cancellation:
                verify_precommit_cancellation(root, program, install_environment, log, target, stamp_a, app_a)
                print("PASS opt-out and withdrawal before exchange", flush=True)
                return
            if options.exercise_preferences or options.http:
                updater = data / "Software Updates"
                if options.http:
                    assert not (root / "feed.log").exists()
                else:
                    wait_for("the coordinator to see disabled checks", lambda: (updater / "observation.json").is_file())
                    assert read(updater, "observation").get("lastAttempt") is None
                assert not (updater / "Download").exists()
                set_preferences(root, program, install_environment, log, checks=True)
                wait_for("the check-only offer", lambda: read(updater, "observation").get("offer"))
                assert not read(updater, "preferences")["installs"]
                assert not (updater / "Download").exists()
                assert info(target)["FabricBuildID"] == stamp_a
                print("Checks off made no request. Turning checks back on found the offer and left installation off.", flush=True)
                if manual_install:
                    if options.manual_from_rail:
                        account.install_from_rail(app_a["process"])
                    else:
                        account.install_from_preferences(app_a["process"])
                    wait_for(
                        "the manual install's authorization",
                        lambda: read(updater, "observation").get("installOnce") or (root / ".Fabric.Update/transaction.json").exists(),
                    )
                else:
                    set_preferences(root, program, install_environment, log, installs=True)
                if options.http and not manual_install:
                    if options.tamper:
                        failure = wait_for("signature verification to reject the DMG", lambda: read(updater, "delivery-failure"))
                        assert "couldNotVerify" in failure["problem"]
                        assert not (root / ".Fabric.Update/transaction.json").exists()
                        assert info(target)["FabricBuildID"] == stamp_a
                        assert ready(root, "app", stamp_a)["process"] == app_a["process"]
                        print("PASS digest-correct image with a modified signed bundle was rejected", flush=True)
                        return
                    wait_for("the opted-in role to fetch and stage the DMG", lambda: (updater / "candidate.json").is_file())
                    assert not (root / ".Fabric.Update/transaction.json").exists()
                    if options.role == "gui":
                        time.sleep(3)
                        assert not (root / ".Fabric.Update/transaction.json").exists()
                        assert ready(root, "app", stamp_a)["process"] == app_a["process"]
                        print("The staged update left A running during recent input.", flush=True)
                        set_idle(root, 600)
            if options.interrupt_exchange:
                journal = root / ".Fabric.Update"
                wait_for("physical exchange before the writable barrier", lambda: read(journal, "transaction")["phase"] == "exchanged")
                assert info(target)["FabricBuildID"] == stamp_b
                assert not (root / "probe.json").exists()
                installer.kill()
                installer.wait(timeout=5)
                (root / "hold-probe").unlink()
                installer = None
                if options.disabled_worker:
                    # With no worker allowed, the next normal GUI launch must recover before opening its stores.
                    open_gui(target, environment)
                wait_for("a parked role starts an orphan recovery helper", lambda: read(root, "recovery-started"), 25)
                print("The parked role restarted the coordinator after exchange and before bootstrap", flush=True)
            wait_for("B committed and healthy", lambda: read(root, "completed") == stamp_b, 120)
            if installer and installer.wait(timeout=5) != 0:
                raise RuntimeError("the update helper failed")
            if loaded:
                worker_b = wait_for("B worker ready", lambda: ready(root, "worker", stamp_b))
                assert worker_b["process"] != worker_a["process"]
                wait_for("B worker’s real agent_status row", lambda: attest_worker(data, worker_b))
                if account:
                    assert attest_registration(data, stamp_b, target)
                if options.http and options.role == "worker":
                    assert time.monotonic() - worker_ready >= 59
                assert read(root, "worker-parked") == stamp_a
                print(f"B worker {worker_b['process']} {stamp_b}", flush=True)
            else:
                status = run("/bin/launchctl", "print-disabled", domain, capture_output=True, text=True).stdout
                assert f'"{label}" => disabled' in status and not (root / "worker.json").exists()
                print("The fixture launchd job remained disabled and B did not launch a worker", flush=True)
            if options.role == "gui":
                app_b = wait_for("B app ready", lambda: ready(root, "app", stamp_b))
                assert app_b["process"] != app_a["process"]
                assert not frontmost_is(app_b["process"])
                print(f"B app {app_b['process']} {stamp_b}", flush=True)
                if account:
                    account.check_draft(app_b["process"])
                    account.check_delivery()
            else:
                assert not (root / "app.json").exists()
                if account:
                    account.check_delivery()
                    assert not (root / "app.json").exists()
                    print("B’s worker sent the outbox entry while the GUI stayed closed", flush=True)
                    open_gui(target, environment)
                    app_b = wait_for("later manual launch of B", lambda: ready(root, "app", stamp_b))
                    account.check_draft(app_b["process"])
            assert info(target)["CFBundleShortVersionString"] == "1.10.0"
            assert read(root / ".Fabric.Update", "transaction")["phase"] == "finished"
            if manual_install:
                assert not read(data / "Software Updates", "preferences")["installs"]
            if options.http:
                requests = (root / "feed.log").read_text()
                assert " /releases/download/v1.10.0/" in requests and " 304 " in requests
                print("Normal scheduling downloaded the DMG and revalidated Latest over loopback HTTP.", flush=True)
            print(f"PASS {options.role} A-to-B", flush=True)
    finally:
        if installer and installer.poll() is None:
            installer.terminate()
            try:
                installer.wait(timeout=5)
            except subprocess.TimeoutExpired:
                installer.kill()
                installer.wait(timeout=5)
        if loaded:
            subprocess.run(["/bin/launchctl", "bootout", service], check=False, capture_output=True)
        if disabled:
            subprocess.run(["/bin/launchctl", "enable", service], check=False, capture_output=True)
        stop_fixture_process(root / "app.json", program)
        stop_fixture_process(root / "recovery-started.json", program)
        if account:
            account.stop()
        if server:
            server.shutdown()
            server.server_close()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, TimeoutError, AssertionError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
