"""Persistent isolated conversation fixture for visual comparisons."""
import json
import os
import re
import time
import uuid
from pathlib import Path

import backends
import kit
import matrix
import steps
from rows_activity_inbox import send
from rows_b9_b19 import set_presence, set_typing
from rows_c2 import upload, send_media

ROOT = Path('/Users/omarabdulla/personal/matrix/.build/slack-match')
SANDBOX = ROOT / 'sandbox'


def atomic_json(path, value):
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')
    os.chmod(tmp, 0o600)
    tmp.replace(path)


def image_bytes():
    # 256 x 144, two swatches, built without external libraries.
    import struct
    import zlib
    width, height = 256, 144
    raw = b''.join(b'\0' + bytes((29, 51, 84)) * 128 + bytes((31, 130, 115)) * 128 for _ in range(height))
    def chunk(kind, data):
        return struct.pack('!I', len(data)) + kind + data + struct.pack('!I', zlib.crc32(kind + data) & 0xffffffff)
    return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('!2I5B', width, height, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')


def perform(req, app, users, rooms):
    op = req['op']
    if op == 'picture':
        name, folder = req['name'], req.get('set', 'baseline')
        if not all(re.fullmatch(r'[A-Za-z0-9_-]+', x) for x in (name, folder)):
            raise ValueError('picture name and set must contain only letters, digits, underscore or hyphen')
        target = ROOT / 'captures' / folder
        target.mkdir(parents=True, exist_ok=True)
        app.ax('key-look', 'on', backend=backends.IN_APP)
        shot = app.in_app_picture('sandbox-' + uuid.uuid4().hex, name, including_sheets=True)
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
        if command not in ('tree', 'look', 'press', 'keys', 'rows', 'focus', 'select', 'menu', 'action', 'set', 'press-pick', 'popup-pick', 'pressed-menu', 'pointer', 'key-look', 'inventory', 'rows-record'):
            raise ValueError('unsupported driver command')
        result = app.ax(command, *req.get('args', []), backend=backends.IN_APP)
        return {'stdout': result.stdout, 'stderr': result.stderr}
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


@kit.row('SLACK1', 'Persistent seeded visual comparison sandbox')
def slack_sandbox(t):
    SANDBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.chmod(SANDBOX, 0o700)
    for name in ('requests', 'responses'):
        (SANDBOX / name).mkdir(exist_ok=True, mode=0o700)
    server = t.server()
    names = {'omar': 'Omar Abdulla', 'alex': 'Alex Morgan', 'sam': 'Sam Green', 'jordan': 'Jordan Lee'}
    users = {key: server.register(key) for key in names}
    for key, user in users.items():
        user.call('PUT', f'/_matrix/client/v3/profile/{matrix.quote(user.user_id)}/displayname', {'displayname': names[key]})
    owner = users['omar']
    channel = owner.call('POST', '/_matrix/client/v3/createRoom', {'name': 'all-omars-workspace', 'preset': 'public_chat', 'visibility': 'public'})['room_id']
    private = owner.create_room('design-reference')
    owner.call('PUT', f'/_matrix/client/v3/rooms/{matrix.quote(channel)}/state/m.room.topic', {'topic': 'Share announcements and updates about company news, upcoming events, or teammates who deserve some kudos. ⭐'})
    for user in list(users.values())[1:]:
        owner.invite(channel, user.user_id)
        user.join(channel)
    owner.invite(private, users['alex'].user_id)
    users['alex'].join(private)
    dm = users['alex'].create_room('Alex Morgan', invite=[owner.user_id], direct=True)
    owner.join(dm)
    owner.call('PUT', f'/_matrix/client/v3/user/{matrix.quote(owner.user_id)}/account_data/m.direct', {users['alex'].user_id: [dm]})
    rooms = {'all-omars-workspace': channel, 'design-reference': private, 'Alex Morgan': dm}
    parent = owner.send_text(channel, 'Hey this is an example of a message in my own server')
    perform({'op': 'send', 'body': 'Thread reply for the dark-mode UI reference.', 'thread': parent}, None, users, rooms)
    owner.send_text(channel, 'Dark-mode UI reference')
    edited = owner.send_text(channel, 'Example for the desktop reference.')
    perform({'op': 'edit', 'event_id': edited, 'body': 'Edited example for the desktop reference.'}, None, users, rooms)
    perform({'op': 'reaction', 'event_id': edited, 'key': '👍'}, None, users, rooms)
    owner.send_text(channel, 'Image preview reference')
    data = image_bytes()
    mxc = upload(owner, data, 'image/png', 'sample-swatches.png')
    send_media(owner, channel, 'm.image', 'sample-swatches.png', mxc, {'mimetype': 'image/png', 'w': 256, 'h': 144, 'size': len(data)})
    for body in ('Atlas window reference', 'Second line of the motion sample', 'Third line of the motion sample', 'Atlas window reference · grouped follow-up', 'Reference help article\nhttps://slack.com/help/articles/115005265703-Create-a-channel', 'Atlas wrapping and collapse sample\n' + '01. Keep this entire line and its closing punctuation visible while measuring the message. The following sentence adds another ' * 8):
        owner.send_text(dm, body)
    send(owner, dm, {'msgtype': 'm.text', 'body': 'Code block\nprint("Hello, world!")', 'format': 'org.matrix.custom.html', 'formatted_body': '<p>Code block</p><pre><code>print("Hello, world!")</code></pre>'})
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
    send_media(owner, dm, 'm.file', 'reference-palette.pdf', pdf_mxc, {'mimetype': 'application/pdf', 'size': len(pdf)})
    reaction_target = owner.send_text(dm, 'Reference interaction target for this capture. Revised.')
    for key in ('👍', '🎉', '❤️'):
        perform({'op': 'reaction', 'room': 'Alex Morgan', 'event_id': reaction_target, 'key': key}, None, users, rooms)
    app = t.launch(agent=False, attention='attended', arguments=['-AppleInterfaceStyle', 'Dark'])
    steps.sign_in(t, app, server, owner)
    steps.wait_listed(t, app, 'all-omars-workspace')
    app.select('role=AXCell;label=all-omars-workspace')
    steps.wait_open(t, app, 'all-omars-workspace')
    app.resize(1399, 978)
    state = {'pid': app.pid, 'runner_pid': os.getpid(), 'checkout': str(kit.REPO), 'driver_socket': str(app.socket), 'driver': str(kit.AXDRIVE), 'data_root': str(t.root), 'server_url': server.url, 'users': {key: {'user_id': u.user_id, 'token': u.token} for key, u in users.items()}, 'rooms': rooms, 'events': {'thread_parent': parent, 'edited': edited}, 'instance': t.instance.number}
    atomic_json(SANDBOX / 'state.json', state)
    try:
        deadline = time.monotonic() + 10 * 60 * 60
        while time.monotonic() < deadline and not (SANDBOX / 'stop').exists():
            for path in sorted((SANDBOX / 'requests').glob('*.json')):
                try:
                    request = json.loads(path.read_text())
                    result = {'ok': True, 'result': perform(request, app, users, rooms)}
                except Exception as error:
                    result = {'ok': False, 'error': f'{type(error).__name__}: {error}'}
                atomic_json(SANDBOX / 'responses' / path.name, result)
                path.unlink(missing_ok=True)
            time.sleep(0.2)
    finally:
        (SANDBOX / 'state.json').unlink(missing_ok=True)
        (SANDBOX / 'stop').unlink(missing_ok=True)
