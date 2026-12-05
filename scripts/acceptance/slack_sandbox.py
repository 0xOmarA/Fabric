#!/usr/bin/env python3
"""Control the isolated visual comparison sandbox.

`request` accepts a JSON object, or @FILE. Operations: send (body, optional
user, room, mentions, thread, reply_to and formatted_body), edit (body,
event_id), reaction (event_id, key), typing (typing boolean, optional
timeout_ms), presence (presence, optional status), mark_read (event_id),
open_room (room), and driver (command and args). Users are omar, alex, sam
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

ROOT = Path('/Users/omarabdulla/personal/matrix/.build/slack-match')
SANDBOX = ROOT / 'sandbox'
REPO = Path(__file__).resolve().parents[2]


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
        if str(checkout / 'scripts/acceptance/run.py') not in runner or 'SLACK1' not in runner or expected not in app:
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
        return pid if '/scripts/acceptance/run.py' in command and 'SLACK1' in command else None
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
        if not state():
            raise RuntimeError('sandbox stopped before answering')
        time.sleep(0.2)
    raise TimeoutError('request timed out; it may still run')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    start = sub.add_parser('start')
    start.add_argument('--instance', type=int, default=147)
    start.add_argument('--no-build', action='store_true')
    start.add_argument('--may-come-forward', action='store_true', help='allow the kit to foreground the test copy while the lead-owned away marker exists')
    sub.add_parser('stop')
    sub.add_parser('status')
    req = sub.add_parser('request')
    req.add_argument('json', help='JSON object, or @path to a JSON file')
    pic = sub.add_parser('picture')
    pic.add_argument('name')
    pic.add_argument('--set', default='baseline')
    pic.add_argument('--inactive', action='store_true')
    pic.add_argument('--window-of', help='draw the window holding what this Accessibility query matches, such as a popup')
    recording = sub.add_parser('record')
    recording.add_argument('name')
    recording.add_argument('seconds', type=float)
    flicker = sub.add_parser('flicker')
    flicker.add_argument('folder')
    for name in ('tree', 'look', 'press', 'keys', 'rows', 'pointer', 'key-look', 'inventory'):
        p = sub.add_parser(name)
        p.add_argument('args', nargs='*')
    args = parser.parse_args()
    SANDBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    if args.command == 'start':
        if state() or starting():
            raise RuntimeError('sandbox is already running or starting')
        (SANDBOX / 'stop').unlink(missing_ok=True)
        for directory in ('requests', 'responses'):
            (SANDBOX / directory).mkdir(exist_ok=True, mode=0o700)
            for path in (SANDBOX / directory).glob('*.json'):
                path.unlink()
        command = [str(REPO / 'scripts/acceptance.sh'), '--only', 'SLACK1', '--instance', str(args.instance), '--driver', 'outside']
        if args.no_build:
            command.append('--no-build')
        if args.may_come_forward:
            command.append('--may-come-forward')
        with (SANDBOX / 'runner.log').open('ab') as log:
            process = subprocess.Popen(command, cwd=REPO, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        (SANDBOX / 'runner.pid').write_text(str(process.pid))
        print(f'Started runner {process.pid}; see {SANDBOX / "runner.log"}. Use status to check readiness.')
    elif args.command == 'stop':
        if not state() and not starting():
            raise RuntimeError('sandbox is not running or starting')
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
        slack_sandbox_record.record(args.name, args.seconds, current['pid'])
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
