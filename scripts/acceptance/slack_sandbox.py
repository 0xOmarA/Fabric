#!/usr/bin/env python3
"""Control the isolated visual comparison sandbox (acceptance row SLACK1).

Instances. Every command takes --instance N (before or after the command), else FABRIC_SANDBOX_INSTANCE, else 147.
Instance 147 is the lead's, started from the main checkout; 148 and 149 are the helpers', each started from its own
git worktree. `start` builds and runs the checkout this script lives in, and `relaunch` builds the checkout the
instance was started from (state.json "checkout"). The kit keeps instances apart by number: app copy
/private/tmp/fabric-acceptance/N/apps/app.fabric.mac.acceptance.N/Fabric.app, data root and driver socket under
/private/tmp/fabric-acceptance/N/SLACK1/root, dummy server ports from 18600 + 10 N, and a machine-wide lock per number.
Each instance's state (state.json, requests/, responses/, runner.log, runner.pid, stop) lives in the main checkout's
.build/slack-match/sandbox/N/, so every worktree finds every instance; 147 keeps .build/slack-match/sandbox/ itself.
A worktree without .tools gets a link to the main checkout's on start.
Pictures still go to .build/slack-match/captures/<set>/, shared by all instances, so helpers use their own set names.

Commands:
  start [--no-build]  build this checkout and start the runner in the background (seeds a new server); see `wait`
  wait [--timeout S]  wait until the instance answers; prints "ready", or "failed" with the runner's errors
  relaunch            build, quit the copy, swap the new bundle in at the same path and reopen it in the background on
                      the same server, data root and session (rooms, messages, drafts survive); prints "ready" with the
                      new pid and build, or "failed" with the build errors. Much faster than stop and start
  stop, status        stop the runner (it cleans up everything), or print the instance's state
  picture, record, flicker, request, and the driver commands tree, look, press, keys, rows, pointer, key-look, inventory

`request` accepts a JSON object, or @FILE. Operations: send (body, optional
user, room, mentions, thread, reply_to and formatted_body), edit (body,
event_id), reaction (event_id, key), typing (typing boolean, optional
timeout_ms), presence (presence, optional status), mark_read (event_id),
open_room (room), driver (command and args), and seed_spaces (a space tree: Northwind Labs
with subspaces, joined and unjoined rooms and a DM, and the small Book Club; its rooms then open by name). Users are omar, alex, sam
and jordan. Rooms are all-omars-workspace, design-reference and Alex Rivera.
For example: request '{"op":"typing","user":"alex","typing":true}'
"""
import argparse
import json
import os
import subprocess
import sys
import time
import uuid
from pathlib import Path

# Shared by every checkout and worktree (rows_slack_sandbox.py keeps the same layout).
MAIN = Path('/Users/omarabdulla/personal/matrix')
ROOT = MAIN / '.build' / 'slack-match'
REPO = Path(__file__).resolve().parents[2]
DEFAULT_INSTANCE = 147
INSTANCE = DEFAULT_INSTANCE
SANDBOX = ROOT / 'sandbox'


def state_folder(instance):
    return ROOT / 'sandbox' if instance == DEFAULT_INSTANCE else ROOT / 'sandbox' / str(instance)


def state():
    try:
        data = json.loads((SANDBOX / 'state.json').read_text())
        if not isinstance(data['pid'], int) or not isinstance(data['runner_pid'], int) or min(data['pid'], data['runner_pid']) <= 1:
            return None
        os.kill(data['runner_pid'], 0)
        os.kill(data['pid'], 0)
        runner = subprocess.run(['/bin/ps', '-p', str(data['runner_pid']), '-o', 'command='], capture_output=True, text=True).stdout
        app = subprocess.run(['/bin/ps', '-p', str(data['pid']), '-o', 'command='], capture_output=True, text=True).stdout
        instance = int(data['instance'])
        expected = f'/private/tmp/fabric-acceptance/{instance}/apps/app.fabric.mac.acceptance.{instance}/Fabric.app/Contents/MacOS/Fabric'
        checkout = Path(data.get('checkout') or Path(data['driver']).parents[3])
        if instance != INSTANCE or str(checkout / 'scripts/acceptance/run.py') not in runner or 'SLACK1' not in runner or expected not in app:
            return None
        return data
    except (OSError, ValueError, KeyError):
        return None


def starting():
    try:
        pid = int((SANDBOX / 'runner.pid').read_text())
        if pid <= 1:
            return None
        os.kill(pid, 0)
        command = subprocess.run(['/bin/ps', '-p', str(pid), '-o', 'command='], capture_output=True, text=True).stdout
        return pid if '/scripts/acceptance/run.py' in command and 'SLACK1' in command and f'--instance {INSTANCE} ' in command + ' ' else None
    except (OSError, ValueError):
        return None


def request(body, timeout=60):
    if not state():
        raise RuntimeError('sandbox is not running')
    ident = uuid.uuid4().hex
    path = SANDBOX / 'requests' / (ident + '.json')
    temp = path.with_suffix('.tmp')
    temp.write_text(json.dumps(body, ensure_ascii=False))
    os.chmod(temp, 0o600)
    temp.replace(path)
    response = SANDBOX / 'responses' / path.name
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if response.exists():
            result = json.loads(response.read_text())
            response.unlink()
            if not result['ok']:
                raise RuntimeError(result['error'])
            return result['result']
        if not state() and not starting():
            raise RuntimeError('sandbox stopped before answering')
        time.sleep(0.2)
    raise TimeoutError('request timed out; it may still run')


def runner_errors(limit=12):
    """The last error lines of the instance's runner.log: compiler errors first, else the log's tail."""
    try:
        lines = (SANDBOX / 'runner.log').read_text(errors='replace').splitlines()
    except OSError:
        return []
    errors = [line for line in lines if 'error:' in line or 'FAILED' in line or 'failed' in line]
    return (errors or lines)[-limit:]


def wait(timeout):
    """Waits until the instance's state is written and its in-app driver answers; False when the runner ended first."""
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if state():
            try:
                request({'op': 'driver', 'command': 'tree', 'args': []}, timeout=60)
                return True
            except (RuntimeError, TimeoutError):
                pass
        elif not starting():
            return False
        time.sleep(1)
    return False


def main():
    global INSTANCE, SANDBOX
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument('--instance', type=int, default=argparse.SUPPRESS, help='sandbox instance (default: FABRIC_SANDBOX_INSTANCE, else 147)')
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter, parents=[common])
    sub = parser.add_subparsers(dest='command', required=True)
    start = sub.add_parser('start', parents=[common])
    start.add_argument('--no-build', action='store_true')
    start.add_argument('--may-come-forward', action='store_true', help='allow the kit to foreground the test copy while the lead-owned away marker exists')
    waiting = sub.add_parser('wait', parents=[common])
    waiting.add_argument('--timeout', type=float, default=1800)
    sub.add_parser('relaunch', parents=[common])
    sub.add_parser('stop', parents=[common])
    sub.add_parser('status', parents=[common])
    req = sub.add_parser('request', parents=[common])
    req.add_argument('json', help='JSON object, or @path to a JSON file')
    pic = sub.add_parser('picture', parents=[common])
    pic.add_argument('name')
    pic.add_argument('--set', default='baseline')
    pic.add_argument('--inactive', action='store_true')
    pic.add_argument('--window-of', help='draw the window holding what this Accessibility query matches, such as a popup')
    recording = sub.add_parser('record', parents=[common])
    recording.add_argument('name')
    recording.add_argument('seconds', type=float)
    recording.add_argument('--panels', action='store_true', help="also capture the app's panels and menus over the window")
    flicker = sub.add_parser('flicker', parents=[common])
    flicker.add_argument('folder')
    for name in ('tree', 'look', 'press', 'keys', 'rows', 'pointer', 'key-look', 'inventory'):
        p = sub.add_parser(name, parents=[common])
        p.add_argument('args', nargs='*')
    args = parser.parse_args()
    INSTANCE = getattr(args, 'instance', None) or int(os.environ.get('FABRIC_SANDBOX_INSTANCE') or DEFAULT_INSTANCE)
    SANDBOX = state_folder(INSTANCE)
    SANDBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    if args.command == 'start':
        if state() or starting():
            raise RuntimeError(f'sandbox {INSTANCE} is already running or starting')
        tools = REPO / '.tools'
        if not tools.exists() and REPO != MAIN:
            # A worktree shares the main checkout's tools (tuwunel, the build queue), as the other worktrees do.
            tools.symlink_to(MAIN / '.tools')
        (SANDBOX / 'stop').unlink(missing_ok=True)
        for directory in ('requests', 'responses'):
            (SANDBOX / directory).mkdir(exist_ok=True, mode=0o700)
            for path in (SANDBOX / directory).glob('*.json'):
                path.unlink()
        command = [str(REPO / 'scripts/acceptance.sh'), '--only', 'SLACK1', '--instance', str(INSTANCE), '--driver', 'outside']
        if args.no_build:
            command.append('--no-build')
        if args.may_come_forward:
            command.append('--may-come-forward')
        with (SANDBOX / 'runner.log').open('ab') as log:
            process = subprocess.Popen(command, cwd=REPO, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        (SANDBOX / 'runner.pid').write_text(str(process.pid))
        print(f'Started runner {process.pid} for instance {INSTANCE} from {REPO}; see {SANDBOX / "runner.log"}. Use wait or status to check readiness.')
    elif args.command == 'wait':
        if wait(args.timeout):
            print('ready')
        else:
            print('failed')
            print('\n'.join(runner_errors()))
            return 1
    elif args.command == 'relaunch':
        current = state()
        if not current:
            raise RuntimeError(f'sandbox {INSTANCE} is not running')
        if Path(current['checkout']) != REPO:
            print(f'note: instance {INSTANCE} was started from {current["checkout"]}; that checkout is built', file=sys.stderr)
        started = time.monotonic()
        try:
            result = request({'op': 'relaunch'}, timeout=1800)
        except (RuntimeError, TimeoutError) as error:
            print('failed')
            print(str(error))
            return 1
        print('ready')
        print(json.dumps(dict(result, seconds=round(time.monotonic() - started, 1)), ensure_ascii=False))
    elif args.command == 'stop':
        if not state() and not starting():
            raise RuntimeError(f'sandbox {INSTANCE} is not running or starting')
        (SANDBOX / 'stop').touch()
        print('Stop requested; the acceptance runner will clean up.')
    elif args.command == 'status':
        current = state()
        if not current:
            print(('Sandbox is starting; see ' if starting() else 'Sandbox is not running; see ') + str(SANDBOX / 'runner.log'))
            return 1
        print(json.dumps({k: v for k, v in current.items() if k != 'users'}, indent=2))
    elif args.command == 'record':
        import slack_sandbox_record
        current = state()
        if not current:
            raise RuntimeError('sandbox is not running')
        slack_sandbox_record.record(args.name, args.seconds, current['pid'], args.panels)
    elif args.command == 'flicker':
        import slack_sandbox_record
        slack_sandbox_record.flicker(args.folder)
    elif args.command == 'request':
        value = Path(args.json[1:]).read_text() if args.json.startswith('@') else args.json
        print(json.dumps(request(json.loads(value)), ensure_ascii=False, indent=2))
    elif args.command == 'picture':
        print(json.dumps(request({'op': 'picture', 'name': args.name, 'set': args.set,
                                  'inactive': args.inactive, 'window_of': args.window_of}), ensure_ascii=False, indent=2))
    else:
        result = request({'op': 'driver', 'command': args.command, 'args': args.args})
        print(result['stdout'], end='')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, TimeoutError, ValueError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
