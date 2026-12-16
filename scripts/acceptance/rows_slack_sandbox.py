"""Persistent isolated conversation fixture for visual comparisons."""
import json
import os
import re
import shutil
import time
import uuid
from datetime import datetime
from pathlib import Path

import backends
import kit
import matrix
import notify
import steps
from rows_activity_inbox import send
from rows_b9_b19 import set_presence, set_typing
from rows_c2 import upload

# Shared by every checkout and worktree, so any checkout's slack_sandbox.py finds every instance's state.
ROOT = Path('/Users/omarabdulla/personal/matrix/.build/slack-match')
SANDBOX = ROOT / 'sandbox'
DEFAULT_INSTANCE = 147


# The copy copies and pastes on a pasteboard of its own, never the owner's clipboard.
PRIVATE_PASTEBOARD = {'FABRIC_SUITE_PRIVATE_PASTEBOARD': '1'}
# The reference Slack's window: the copy opens at it, since a resize right after a move is cut to fit under the old top.
WINDOW = (1399, 978)
LAUNCH_ENV = {**PRIVATE_PASTEBOARD, 'FABRIC_SUITE_WINDOW_SIZE': f'{WINDOW[0]}x{WINDOW[1]}'}


def state_folder(instance):
    """The instance's state, requests, responses and stop file; 147 keeps the original folder (slack_sandbox.py)."""
    return SANDBOX if instance == DEFAULT_INSTANCE else SANDBOX / str(instance)


SEED_TOKEN = 'fabric-sandbox-seed'
prior_frontmost = None


def check_real_input(req):
    """Stop on any external input or loss of the lead's away marker or monitor."""
    if not kit.MAY_COME_FORWARD or not kit.OWNER_AWAY.exists():
        raise RuntimeError('foreground use requires --may-come-forward and the lead-owned away marker')
    monitor = int(req.get('monitor_pid', 0))
    flag = SANDBOX / 'input-detected'
    if flag.exists():
        raise RuntimeError('external input detected; stopping foreground and pointer use')
    if monitor <= 1:
        raise RuntimeError('a running input monitor is required')
    result = kit.run(['/bin/ps', '-p', str(monitor), '-o', 'command='], check=False)
    if result.returncode or str(SANDBOX / 'input-watch') not in result.stdout:
        raise RuntimeError('the input monitor is not running')


def seed_event(user, room, content, hour, minute, event_type='m.room.message'):
    """Send an event for the local account at the reference time through the local appservice."""
    when = datetime.now().astimezone().replace(hour=hour, minute=minute, second=0, microsecond=0)
    ts = int(when.timestamp() * 1000)
    path = (f'/_matrix/client/v3/rooms/{matrix.quote(room)}/send/{event_type}/{uuid.uuid4().hex}'
            f'?user_id={matrix.quote(user.user_id)}&ts={ts}')
    return matrix.request(user.base, 'PUT', path, SEED_TOKEN, content)['event_id']


def sign_in_with_recovery(t, app, server, owner):
    """Set up recovery on this test account, then finish its first-run pages."""
    steps.sign_in(t, app, server, owner, keep_first_run=True)
    recovered = False
    try:
        page = t.wait('the first-run page', lambda: steps.first_run_page(app), 60)
        if page == 'Keep your messages safe':
            app.wait_for('the recovery setup button', 30, role='AXButton', label='Set Up Recovery')
            app.press('role=AXButton;label=Set Up Recovery')
            key_pattern = re.compile(r'^[1-9A-HJ-NP-Za-km-z]{4}( [1-9A-HJ-NP-Za-km-z]{4}){11}$')

            def recovery_key():
                for node in app.tree():
                    for field in ('value', 'title', 'description'):
                        value = ' '.join(str(node.get(field) or '').split())
                        if key_pattern.fullmatch(value):
                            return value
                return None

            key = t.wait('the test recovery key to be generated', recovery_key, 180)
            field = app.wait_for('the last group field', 30, role='AXTextField', label='Last Group')
            app.set('path=' + field['path'], key.split()[-1])
            app.press('role=AXButton;exact=Continue')
            t.wait('the recovery page to finish', lambda: steps.first_run_page(app) != page, 60)
            recovered = True
    except kit.Fail as error:
        t.note('test recovery setup did not complete: ' + str(error))
    steps.skip_first_run(t, app, required=False)
    return recovered


def atomic_json(path, value):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')
    os.chmod(tmp, 0o600)
    tmp.replace(path)


def image_bytes():
    # The four reference swatches, built without external libraries.
    import struct
    import zlib
    width, height = 256, 144
    colours = (((29, 52, 85), (27, 134, 121)), ((237, 182, 81), (210, 119, 100)))
    raw = b''.join(b'\0' + bytes(colours[y // 72][0]) * 128 + bytes(colours[y // 72][1]) * 128 for y in range(height))
    def chunk(kind, data):
        return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', zlib.crc32(kind + data) & 0xffffffff)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('!2I5B', width, height, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')


def seed_spaces(users, rooms):
    """Seeds a real space tree beside the workspace: Northwind Labs, with a photo, the subspaces Engineering (holding
    Platform a level deeper) and Design, joined and unjoined rooms (suggested and not), a private room, a room with
    unreads and a mention, a direct conversation, a long room name; and the small Book Club with no photo. Adds every
    room to `rooms` by name and returns their IDs."""
    owner, alex, sam, jordan = users['omar'], users['alex'], users['sam'], users['jordan']

    def space(name, by=owner, photo=None):
        content = {'name': name, 'preset': 'public_chat', 'visibility': 'public', 'creation_content': {'type': 'm.space'}}
        if photo:
            content['initial_state'] = [{'type': 'm.room.avatar', 'state_key': '', 'content': {'url': photo}}]
        room = by.call('POST', '/_matrix/client/v3/createRoom', content)['room_id']
        if by is not owner:
            owner.join(room)
        return room

    def room(name, by=owner, public=True, joined=True, topic=None):
        content = {'name': name, 'preset': 'public_chat' if public else 'private_chat', 'visibility': 'public' if public else 'private'}
        if topic:
            content['topic'] = topic
        made = by.call('POST', '/_matrix/client/v3/createRoom', content)['room_id']
        if joined and by is not owner:
            if not public:
                by.invite(made, owner.user_id)
            owner.join(made)
        return made

    def place(parent, child, suggested=False, by=owner):
        by.call('PUT', f'/_matrix/client/v3/rooms/{matrix.quote(parent)}/state/m.space.child/{matrix.quote(child)}',
                {'via': ['localhost'], 'suggested': suggested})

    photo = upload(owner, image_bytes(), 'image/png', 'northwind.png')
    labs = space('Northwind Labs', photo=photo)
    engineering, design, platform = space('Engineering'), space('Design'), space('Platform')
    book = space('Book Club')
    made = {}
    made['general'] = room('general', topic='Company-wide announcements and work-based matters')
    made['random'] = room('random', by=alex)
    made['leadership'] = room('leadership', public=False)
    made['launch-planning'] = room('launch-planning', by=alex)
    made['customer-feedback'] = room('customer-feedback', by=sam, joined=False)
    made['events'] = room('events', by=jordan, joined=False)
    made['backend'] = room('backend', by=alex)
    made['frontend'] = room('frontend')
    made['infrastructure-reliability-and-incident-response-coordination'] = room('infrastructure-reliability-and-incident-response-coordination', by=sam)
    made['deploys'] = room('deploys', by=alex, joined=False)
    made['brand'] = room('brand', by=jordan)
    made['design-crit'] = room('design-crit', by=jordan, joined=False)
    made['fiction'] = room('fiction', by=sam)
    made['nonfiction'] = room('nonfiction', by=sam, joined=False)
    for user in (alex, sam, jordan):
        for name in ('general', 'leadership', 'frontend'):
            if name == 'leadership':
                owner.invite(made[name], user.user_id)
            user.join(made[name])
    dm = sam.create_room('Sam Green', invite=[owner.user_id], direct=True, preset='trusted_private_chat')
    owner.join(dm)
    direct = owner.call('GET', f'/_matrix/client/v3/user/{matrix.quote(owner.user_id)}/account_data/m.direct')
    direct.setdefault(sam.user_id, []).append(dm)
    owner.call('PUT', f'/_matrix/client/v3/user/{matrix.quote(owner.user_id)}/account_data/m.direct', direct)
    made['Sam Green'] = dm
    for name in ('general', 'random', 'leadership', 'launch-planning'):
        place(labs, made[name])
    place(labs, made['customer-feedback'], suggested=True)
    place(labs, made['events'])
    place(labs, dm)
    place(labs, engineering)
    place(labs, design)
    for name in ('backend', 'frontend', 'infrastructure-reliability-and-incident-response-coordination'):
        place(engineering, made[name])
    place(engineering, platform)
    place(platform, made['deploys'], suggested=True)
    place(design, made['brand'])
    place(design, made['design-crit'], suggested=True)
    place(book, made['fiction'])
    place(book, made['nonfiction'])
    for body in ('Morning all, standup notes are in the doc', 'Release train leaves at 3'):
        send(alex, made['general'], {'msgtype': 'm.text', 'body': body})
    send(alex, made['launch-planning'], {'msgtype': 'm.text', 'body': 'Omar Abdulla can you review the launch checklist?',
         'm.mentions': {'user_ids': [owner.user_id]}, 'format': 'org.matrix.custom.html',
         'formatted_body': f'<a href="https://matrix.to/#/{owner.user_id}">Omar Abdulla</a> can you review the launch checklist?'})
    send(sam, made['infrastructure-reliability-and-incident-response-coordination'], {'msgtype': 'm.text', 'body': 'Pager rotation updated'})
    send(sam, dm, {'msgtype': 'm.text', 'body': 'Lunch on Thursday?'})
    made.update({'Northwind Labs': labs, 'Engineering': engineering, 'Design': design, 'Platform': platform, 'Book Club': book})
    rooms.update(made)
    return made


def perform(req, app, users, rooms):
    global prior_frontmost
    op = req['op']
    if op in ('foreground', 'restore_foreground', 'real_hover', 'real_click'):
        check_real_input(req)
        if op == 'foreground':
            if prior_frontmost is None:
                prior_frontmost = notify.raise_app(app.pid)
            return {'previous_pid': prior_frontmost}
        if op == 'restore_foreground':
            if prior_frontmost is not None:
                notify.give_back(prior_frontmost)
                prior_frontmost = None
            return {}
        if prior_frontmost is None or notify.int_frontmost() != app.pid:
            raise RuntimeError('the sandbox copy must be foreground before real pointer use')
        at = tuple(req['at']) if req.get('at') else None
        if op == 'real_hover':
            app.hover(req['query'], at=at, real_pointer=True)
        else:
            app.click(req['query'], at=at, modifiers=req.get('modifiers', []), real_pointer=True)
        return {}
    if op == 'picture':
        name, folder = req['name'], req.get('set', 'baseline')
        if not all(re.fullmatch(r'[A-Za-z0-9_-]+', x) for x in (name, folder)):
            raise ValueError('picture name and set must contain only letters, digits, underscore or hyphen')
        target = ROOT / 'captures' / folder
        target.mkdir(parents=True, exist_ok=True)
        app.ax('key-look', 'off' if req.get('inactive') else 'on', backend=backends.IN_APP)
        shot = app.in_app_picture('sandbox-' + uuid.uuid4().hex, name, including_sheets=True, window_of=req.get('window_of'))
        png = target / (name + '.png')
        kit.run(['/usr/bin/sips', '-s', 'format', 'png', shot['path'], '--out', str(png)])
        Path(shot['path']).unlink(missing_ok=True)
        tree = target / (name + '.tree.json')
        tree.write_text(json.dumps(app.walk(60, backends.IN_APP), ensure_ascii=False, indent=2) + '\n')
        inventory = target / (name + '.inventory.jsonl')
        inventory.write_text(app.ax('inventory', backend=backends.IN_APP).stdout)
        return {'picture': str(png), 'tree': str(tree), 'inventory': str(inventory), 'metadata': shot}
    if op == 'driver':
        command = req['command']
        if command not in ('tree', 'look', 'press', 'keys', 'rows', 'focus', 'select', 'menu', 'action', 'set', 'press-pick', 'popup-pick', 'pressed-menu', 'pointer', 'key-look', 'inventory', 'rows-record', 'text-input', 'body-selection'):
            raise ValueError('unsupported driver command')
        result = app.ax(command, *req.get('args', []), backend=backends.IN_APP)
        return {'stdout': result.stdout, 'stderr': result.stderr}
    if op == 'seed_spaces':
        return {'rooms': seed_spaces(users, rooms)}
    if op == 'open_room':
        name = req['room']
        if name not in rooms:
            raise ValueError('unknown room')
        def room_cell():
            return next((node for node in app.tree() if node['role'] == 'AXCell'
                         and (steps.plain_name(kit.name_of(node)) == name
                              or steps.plain_name(kit.name_of(node)).startswith(name + ','))), None)
        if room_cell() is None:
            app.press('role=AXRadioButton;label=Home')
        node = app.row.wait('the conversation list row for ' + name, room_cell, 60)
        app.select('path=' + node['path'])  # not a message: the conversation list row
        steps.wait_open(app.row, app, name)
        return {'room_id': rooms[name]}
    user = users[req.get('user', 'omar')]
    room = rooms[req.get('room', 'all-omars-workspace')]
    if op == 'typing':
        set_typing(user, room, req['typing'], req.get('timeout_ms', 30000))
    elif op == 'presence':
        set_presence(user, req['presence'], req.get('status'))
    elif op == 'mark_read':
        user.call('POST', f'/_matrix/client/v3/rooms/{matrix.quote(room)}/receipt/m.read/{matrix.quote(req["event_id"])}', {})
    elif op == 'reaction':
        return {'event_id': send(user, room, {'m.relates_to': {'rel_type': 'm.annotation', 'event_id': req['event_id'], 'key': req['key']}}, 'm.reaction')}
    elif op in ('send', 'edit'):
        body = req['body']
        content = {'msgtype': 'm.text', 'body': body}
        if req.get('mentions'):
            content['m.mentions'] = {'user_ids': [users[name].user_id for name in req['mentions']]}
        if req.get('formatted_body'):
            content.update(format='org.matrix.custom.html', formatted_body=req['formatted_body'])
        if op == 'edit':
            content = {'msgtype': 'm.text', 'body': '* ' + body, 'm.new_content': content, 'm.relates_to': {'rel_type': 'm.replace', 'event_id': req['event_id']}}
        elif req.get('thread'):
            content['m.relates_to'] = {'rel_type': 'm.thread', 'event_id': req['thread'], 'is_falling_back': True, 'm.in_reply_to': {'event_id': req.get('reply_to', req['thread'])}}
        elif req.get('reply_to'):
            content['m.relates_to'] = {'m.in_reply_to': {'event_id': req['reply_to']}}
        return {'event_id': send(user, room, content)}
    else:
        raise ValueError('unknown operation: ' + op)
    return {}


@kit.row('SLACK1', 'Persistent seeded visual comparison sandbox', manual=True)
def slack_sandbox(t):
    folder = state_folder(t.instance.number)
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(folder, 0o700)
    for name in ('requests', 'responses'):
        (folder / name).mkdir(exist_ok=True, mode=0o700)
    registration = ('appservice = { seed = { as_token = "' + SEED_TOKEN + '", '
                    'hs_token = "fabric-sandbox-homeserver", sender_localpart = "sandboxseed", '
                    'users = [{ exclusive = false, regex = "^@omar:localhost$" }] } }')
    server = t.server(extra_config=[registration])
    names = {'omar': 'Omar Abdulla', 'alex': 'Alex Rivera', 'sam': 'Sam Green', 'jordan': 'Jordan Lee'}
    users = {key: server.register(key) for key in names}
    for key, user in users.items():
        user.call('PUT', f'/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname', {'displayname': names[key]})
    owner = users['omar']
    channel = owner.call('POST', '/_matrix/client/v3/createRoom', {'name': 'all-omars-workspace', 'preset': 'public_chat', 'visibility': 'public'})['room_id']
    private = owner.create_room('design-reference')
    owner.call('PUT', f'/_matrix/client/v3/rooms/{matrix.quote(channel)}/state/m.room.topic', {'topic': 'Share announcements and updates about company news, upcoming events, or teammates who deserve some kudos. ⭐'})
    owner.invite(channel, users['alex'].user_id)
    users['alex'].join(channel)
    owner.invite(private, users['alex'].user_id)
    users['alex'].join(private)
    # A DM as other clients make one: both people at the creator's power, so either can pin.
    dm = users['alex'].create_room('Alex Rivera', invite=[owner.user_id], direct=True, preset='trusted_private_chat')
    owner.join(dm)
    owner.call('PUT', f'/_matrix/client/v3/user/{matrix.quote(owner.user_id)}/account_data/m.direct', {users['alex'].user_id: [dm]})
    rooms = {'all-omars-workspace': channel, 'design-reference': private, 'Alex Rivera': dm}
    space = owner.call('POST', '/_matrix/client/v3/createRoom', {'name': "Omar's Workspace", 'preset': 'private_chat',
                       'creation_content': {'type': 'm.space'}})['room_id']
    for child in rooms.values():
        owner.call('PUT', f'/_matrix/client/v3/rooms/{matrix.quote(space)}/state/m.space.child/{matrix.quote(child)}',
                   {'via': ['localhost']})
    parent = seed_event(owner, channel, {'msgtype': 'm.text', 'body': 'Hey this is an example of a message in my own server'}, 15, 28)
    seed_event(owner, channel, {'msgtype': 'm.text', 'body': 'Thread reply for the dark-mode UI reference.',
               'm.relates_to': {'rel_type': 'm.thread', 'event_id': parent, 'is_falling_back': True,
                                'm.in_reply_to': {'event_id': parent}}}, 15, 50)
    seed_event(owner, channel, {'msgtype': 'm.text', 'body': 'Dark-mode UI reference'}, 15, 51)
    edited = seed_event(owner, channel, {'msgtype': 'm.text', 'body': 'Example for the desktop reference.'}, 15, 51)
    replacement = {'msgtype': 'm.text', 'body': 'Edited example for the desktop reference.'}
    seed_event(owner, channel, {'msgtype': 'm.text', 'body': '* ' + replacement['body'], 'm.new_content': replacement,
               'm.relates_to': {'rel_type': 'm.replace', 'event_id': edited}}, 15, 52)
    perform({'op': 'reaction', 'event_id': edited, 'key': '👍'}, None, users, rooms)
    seed_event(owner, channel, {'msgtype': 'm.text', 'body': 'Image preview reference'}, 16, 14)
    data = image_bytes()
    mxc = upload(owner, data, 'image/png', 'sample-swatches.png')
    seed_event(owner, channel, {'msgtype': 'm.image', 'body': 'sample-swatches.png', 'filename': 'sample-swatches.png',
               'url': mxc, 'info': {'mimetype': 'image/png', 'w': 256, 'h': 144, 'size': len(data)}}, 16, 14)
    for body in ('Atlas window reference', 'Second line of the motion sample', 'Third line of the motion sample', 'Atlas window reference · grouped follow-up', 'Reference help article\nhttps://slack.com/help/articles/115005265703-Create-a-channel', 'Atlas wrapping and collapse sample\n' + '01. Keep this entire line and its closing punctuation visible while measuring the message. The following sentence adds another ' * 8):
        seed_event(owner, dm, {'msgtype': 'm.text', 'body': body}, 18, 50)
    seed_event(owner, dm, {'msgtype': 'm.text', 'body': 'Code block\nprint("Hello, world!")', 'format': 'org.matrix.custom.html', 'formatted_body': '<p>Code block</p><pre><code>print("Hello, world!")</code></pre>'}, 18, 50)
    # A one-page PDF fixture; Slack's original is not present in the atlas.
    objects = [b'<</Type /Catalog /Pages 2 0 R>>', b'<</Type /Pages /Count 1 /Kids [3 0 R]>>',
               b'<</Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Resources <<>> /Contents 4 0 R>>',
               b'<</Length 0>>\nstream\n\nendstream']
    pdf = b'%PDF-1.4\n'
    offsets = []
    for index, obj in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf += f'{index} 0 obj\n'.encode() + obj + b'\nendobj\n'
    xref = len(pdf)
    pdf += f'xref\n0 {len(objects) + 1}\n0000000000 65535 f \n'.encode()
    pdf += b''.join(f'{offset:010} 00000 n \n'.encode() for offset in offsets)
    pdf += f'trailer\n<</Size {len(objects) + 1} /Root 1 0 R>>\nstartxref\n{xref}\n%%EOF\n'.encode()
    pdf_mxc = upload(owner, pdf, 'application/pdf', 'reference-palette.pdf')
    seed_event(owner, dm, {'msgtype': 'm.file', 'body': 'reference-palette.pdf', 'filename': 'reference-palette.pdf',
               'url': pdf_mxc, 'info': {'mimetype': 'application/pdf', 'size': len(pdf)}}, 18, 56)
    reaction_target = seed_event(owner, dm, {'msgtype': 'm.text', 'body': 'Reference interaction target for this capture. Revised.'}, 18, 56)
    for key in ('👍', '🎉', '❤️'):
        perform({'op': 'reaction', 'room': 'Alex Rivera', 'event_id': reaction_target, 'key': key}, None, users, rooms)
    arguments = ['-AppleInterfaceStyle', 'Dark'] + os.environ.get('SLACK_SANDBOX_APP_ARGS', '').split()
    app = t.launch(agent=False, attention='attended', arguments=arguments, extra_env=LAUNCH_ENV)
    recovery = sign_in_with_recovery(t, app, server, owner)
    app.wait_for('the workspace space', 60, role='AXButton', exact="Omar's Workspace")
    app.press("role=AXButton;exact=Omar's Workspace")
    steps.wait_listed(t, app, 'all-omars-workspace')
    app.select('role=AXCell;label=all-omars-workspace')
    steps.wait_open(t, app, 'all-omars-workspace')
    if app.find(role='AXGroup', label='Fabric needs your permission to show notifications'):
        app.press('role=AXButton;exact=Dismiss')
    app.resize(*WINDOW)
    state = {'pid': app.pid, 'runner_pid': os.getpid(), 'checkout': str(kit.REPO), 'driver_socket': str(app.socket), 'driver': str(kit.AXDRIVE), 'data_root': str(t.root), 'server_url': server.url, 'users': {key: {'user_id': u.user_id, 'token': u.token} for key, u in users.items()}, 'rooms': rooms, 'space': space, 'recovery_setup': recovery, 'events': {'thread_parent': parent, 'edited': edited}, 'instance': t.instance.number, 'state_folder': str(folder), 'bundle': str(t.bundle), 'build_id': kit.plist_value(t.bundle, 'FabricBuildID')}
    atomic_json(folder / 'state.json', state)
    try:
        deadline = time.monotonic() + 10 * 60 * 60
        while time.monotonic() < deadline and not (folder / 'stop').exists():
            for path in sorted((folder / 'requests').glob('*.json')):
                try:
                    request = json.loads(path.read_text())
                    if request.get('op') == 'relaunch':
                        app = relaunch(t, app, arguments)
                        state.update(pid=app.pid, driver_socket=str(app.socket), build_id=kit.plist_value(t.bundle, 'FabricBuildID'))
                        atomic_json(folder / 'state.json', state)
                        result = {'ok': True, 'result': {'pid': app.pid, 'build_id': state['build_id'], 'built_from': kit.built_from(t.bundle)}}
                    else:
                        result = {'ok': True, 'result': perform(request, app, users, rooms)}
                except Exception as error:
                    result = {'ok': False, 'error': f'{type(error).__name__}: {error}'}
                atomic_json(folder / 'responses' / path.name, result)
                path.unlink(missing_ok=True)
            time.sleep(0.2)
    finally:
        (folder / 'state.json').unlink(missing_ok=True)
        (folder / 'stop').unlink(missing_ok=True)


def relaunch(t, app, arguments):
    """Builds this checkout, quits the copy, swaps the new build in at the same path and reopens it in the background
    on the same data root, keychain run and server; returns the new app once its in-app driver answers."""
    started = time.monotonic()
    source = kit.build_bundles(False, t.instance, notifying=False)[t.identity]
    built = time.monotonic()
    # The quit Apple event, never the menu or an activation; the copy saves its drafts as it quits. A copy an earlier
    # failed relaunch left ended is only replaced.
    if app.alive():
        t.quit_event(app.pid)
    end = time.monotonic() + 20
    while app.alive() and time.monotonic() < end:
        for button in ('Quit', 'Quit Anyway'):
            # The quit questions' buttons, pressed in the copy; a copy without the question answers nothing.
            app.ax('press', f'role=AXButton;exact={button}', check=False, quick=True, backend=backends.IN_APP)
        time.sleep(0.3)
    if app.alive():
        kit.stop_processes(t.app_folder, [app.pid])
    t.wait('the old copy to end', lambda: not app.alive(), 15)
    shutil.rmtree(kit.guarded_folder(t.bundle))
    kit.run(['/bin/cp', '-cR', str(source), str(t.bundle)])
    app = t.launch(agent=False, attention='attended', arguments=arguments, extra_env=LAUNCH_ENV)
    t.wait('the in-app driver to answer', lambda: app.ax('tree', check=False, backend=backends.IN_APP).returncode == 0, 60)
    t.wait('the main window', lambda: app.find(role='AXWindow', quick=True), 60)
    if app.find(role='AXGroup', label='Fabric needs your permission to show notifications'):
        app.press('role=AXButton;exact=Dismiss')
    app.resize(*WINDOW)
    print(f'  relaunched: build {built - started:.1f} s, swap and reopen {time.monotonic() - built:.1f} s, pid {app.pid}', flush=True)
    return app
