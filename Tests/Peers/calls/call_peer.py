"""The aiortc call peer: an independent 1:1 caller and callee for Fabric's call tests (ES 1.13.2, E7, 4.1).

Media is aiortc's (a 440 Hz tone and video frames carrying the frame-counter picture of ``frame_code.py``);
signalling is the v1.19 VoIP module, written here from the spec and nothing of Fabric's: ``m.call.invite``,
``answer``, ``candidates``, ``select_answer``, ``reject``, ``hangup`` and ``negotiate`` with ``version`` "1" and
a ``party_id``, the glare rule (the call with the lesser ``call_id``, compared by bytes, survives), and the
callee ending when ``select_answer`` names another party. aiortc gathers every candidate before it writes a
description, so its invites and answers embed them in the SDP (non-trickle) unless ``configure`` sets ``trickle``: the
description then goes out without its ``a=candidate`` lines, and its candidates follow in ``m.call.candidates`` events,
one per media section and the last with the end-of-candidates marker (an empty ``candidate``), as a client that trickles
sends them (v1.19 ``m.call.candidates``: "This event is sent by callers after sending an invite and by the callee after
answering. Its purpose is to give the other party additional ICE candidates to try using to communicate."). Candidates
Fabric trickles in ``m.call.candidates`` are added as they arrive, and buffered until a remote description exists.

Two signalling transports:

* ``--transport pipe`` (call-media tests): the peer's call events leave as ``{"event": "signal", "data":
  {"room", "type", "content"}}`` lines, and Fabric's arrive through the ``deliver`` command, so a test drives
  Fabric's real session machine and engine against aiortc without a homeserver and controls the order of
  delivery (glare).
* ``--transport matrix`` (system tests): signalling goes through matrix-nio against tuwunel. Every command of
  the nio base peer (``Tests/Peers/nio/peer.py``: ``login``, ``join``, ``start_sync``, ...) is available, and
  ``m.call.*`` events of other users in synced rooms reach the call machine. The peer runs here, outside the
  shared peer host (``Tests/Peers/nio/peer_host.py``): this process builds its one ``Peer`` with its own
  ``emit``, so the base peer's events (``room_message``, ``sync_failed``, ...) leave on this process's output,
  each also naming the peer (``"peer"``: the ``--user``).

Requests arrive on standard input, answers and events leave on standard output (ES 1.13.2), logs go to
standard error, and the peer exits when standard input closes. Besides ``call_state`` on every phase, the peer
emits ``{"event": "audio_heard", "data": {"call_id", "frames"}}`` once a call has received ``AUDIO_HEARD_FRAMES``
audible decoded frames, so a test waits for the other side's audio on that event instead of polling ``stats``.

Renegotiation (``m.call.negotiate``): a received offer is answered with a negotiate answer unless its age reached its
``lifetime`` (the spec's recipient rule), and ``negotiate`` sends an offer of the peer's own: an ICE restart, a hold or
resume (``direction`` set on every transceiver, WebRTC's hold), or an upgrade (``add_video``); its answer arrives through
``deliver`` like any event. ``state`` reports the negotiations answered and the directions of the remote description's
media sections, so a test sees Fabric's hold, upgrade or share arrive.

Telephone tones (v1.19 "DTMF": clients "can send DTMF as specified by WebRTC"): aiortc as shipped negotiates no
``telephone-event`` codec, so WebRTC cannot send it a tone. ``configure`` with ``accept_tones`` adds RFC 4733's
``telephone-event`` at 48 and 8 kHz to the audio codecs this process offers and answers with, and reads every RTP packet
of that payload type itself (aiortc has no decoder for it): each event that ends (the E bit) is one tone, counted once
for its three end packets by its RTP timestamp. ``expect_tones`` answers once the current call received that many.

A cut route: ``cut_route`` drops every ICE datagram this process sends or receives, as a network gone between the two
sides would, while signalling still flows; ``restore_route`` lets them through again. aiortc does not restart ICE itself
(it keeps its own ICE credentials and the other side's first ones), so a restart offer from the other side is answered
and the connection comes back on the candidate pair that worked before the cut.

Call commands: configure, call, glare_invite, answer, reject, hangup, negotiate, deliver, state,
expect_video_frames, expect_tones, stats, cut_route, restore_route, shutdown.
"""

import argparse
import array
import asyncio
import fractions
import importlib.util
import json
import logging
import math
import secrets
import string
import sys
import tempfile
import time
from pathlib import Path

from aiortc import MediaStreamTrack, RTCConfiguration, RTCPeerConnection, RTCSessionDescription, VideoStreamTrack
from aiortc import codecs as aiortc_codecs
from aiortc.mediastreams import MediaStreamError
from aiortc.rtcrtpparameters import RTCRtpCodecParameters
from aiortc.rtcrtpreceiver import RTCRtpReceiver
from aiortc.sdp import candidate_from_sdp
from av import AudioFrame, VideoFrame

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import frame_code  # noqa: E402

LOG = logging.getLogger("call-peer")

VIDEO_WIDTH = 320
VIDEO_HEIGHT = 240
INVITE_LIFETIME_MS = 90000
# The audible frames after which the remote tone counts as heard: one second of 20 ms frames.
AUDIO_HEARD_FRAMES = 50


# RFC 4733 event codes of the keypad: 0-9 are the digits, 10 is * and 11 is #.
TONE_EVENTS = {**{code: str(code) for code in range(10)}, 10: "*", 11: "#", 12: "A", 13: "B", 14: "C", 15: "D"}
# The payload types offered for telephone-event, clear of aiortc's audio types and of its video types from 97 upwards.
TONE_PAYLOAD_TYPES = {48000: 126, 8000: 127}


class ToneReader:
    """Accepts and decodes RFC 4733 telephone events, which aiortc as shipped neither negotiates nor reads.

    ``install`` is once per process: it adds ``telephone-event`` to ``aiortc.codecs.CODECS["audio"]``, which aiortc's
    offers and answers draw on, and wraps ``RTCRtpReceiver._handle_rtp_packet`` so that a packet whose negotiated codec
    is ``telephone-event`` is decoded here and never reaches aiortc's decoders."""

    sink = None
    installed = False

    @classmethod
    def install(cls, sink):
        cls.sink = sink
        if cls.installed:
            return
        cls.installed = True
        for clock_rate, payload_type in TONE_PAYLOAD_TYPES.items():
            aiortc_codecs.CODECS["audio"].append(
                RTCRtpCodecParameters(mimeType="audio/telephone-event", clockRate=clock_rate, channels=1, payloadType=payload_type)
            )
        original = RTCRtpReceiver._handle_rtp_packet

        async def handle(receiver, packet, arrival_time_ms):
            codecs = getattr(receiver, "_RTCRtpReceiver__codecs", {})
            codec = codecs.get(packet.payload_type)
            if codec is not None and codec.mimeType.lower() == "audio/telephone-event":
                if cls.sink is not None and receiver._enabled:
                    cls.sink(packet.ssrc, packet.timestamp, bytes(packet.payload))
                return
            await original(receiver, packet, arrival_time_ms)

        RTCRtpReceiver._handle_rtp_packet = handle


class RouteCut:
    """Drops every datagram aioice's sockets send or receive while ``cut`` is set: the network between the two sides is
    gone, the process and its signalling are not.

    ``install`` is once per process: it wraps ``aioice.ice.StunProtocol``'s receive and both of its sends."""

    cut = False
    installed = False

    @classmethod
    def install(cls):
        if cls.installed:
            return
        cls.installed = True
        from aioice.ice import StunProtocol

        received = StunProtocol.datagram_received
        send_stun = StunProtocol.send_stun
        send_data = StunProtocol.send_data

        def datagram_received(protocol, data, addr):
            if not cls.cut:
                received(protocol, data, addr)

        def stun(protocol, message, addr):
            if not cls.cut:
                send_stun(protocol, message, addr)

        async def data(protocol, payload, addr):
            if not cls.cut:
                await send_data(protocol, payload, addr)

        StunProtocol.datagram_received = datagram_received
        StunProtocol.send_stun = stun
        StunProtocol.send_data = data


class PeerError(Exception):
    """A failure reported as ``{"ok": false, "error": ...}``."""

    def __init__(self, kind, message):
        super().__init__(message)
        self.kind = kind

    def describe(self):
        return {"kind": self.kind, "message": str(self)}


def emit(message):
    sys.stdout.write(json.dumps(message, separators=(",", ":"), default=str) + "\n")
    sys.stdout.flush()


class ToneTrack(MediaStreamTrack):
    """A 440 Hz tone, 20 ms frames at 48 kHz."""

    kind = "audio"

    def __init__(self):
        super().__init__()
        self.samples = 0
        self.started = None

    async def recv(self):
        if self.started is None:
            self.started = time.monotonic()
        due = self.started + self.samples / 48000
        await asyncio.sleep(max(0.0, due - time.monotonic()))
        count = 960
        data = array.array(
            "h", (int(math.sin(2 * math.pi * 440 * (i + self.samples) / 48000) * 8000) for i in range(count))
        )
        frame = AudioFrame(format="s16", layout="mono", samples=count)
        frame.planes[0].update(data.tobytes())
        frame.sample_rate = 48000
        frame.pts = self.samples
        frame.time_base = fractions.Fraction(1, 48000)
        self.samples += count
        return frame


class CounterVideoTrack(VideoStreamTrack):
    """30 frames a second showing a running counter in the frame-counter picture."""

    def __init__(self):
        super().__init__()
        self.counter = 0

    async def recv(self):
        pts, time_base = await self.next_timestamp()
        frame = VideoFrame(width=VIDEO_WIDTH, height=VIDEO_HEIGHT, format="yuv420p")
        luma, blue, red = frame.planes
        luma.update(frame_code.luma_plane(self.counter, VIDEO_WIDTH, VIDEO_HEIGHT, luma.line_size))
        blue.update(bytes([128]) * blue.buffer_size)
        red.update(bytes([128]) * red.buffer_size)
        frame.pts = pts
        frame.time_base = time_base
        self.counter = (self.counter + 1) & 0xFFFF
        return frame


class Call:
    """One call on this peer: its identity, phase, peer connection and what it received."""

    def __init__(self, room, call_id, party_id, role):
        self.room = room
        self.call_id = call_id
        self.party_id = party_id
        self.role = role
        self.phase = "new"
        self.remote_party = None
        self.remote_user = None
        self.offer = None
        self.pc = None
        self.pending_candidates = []
        self.end_reason = None
        self.video_frames = 0
        self.video_counters = []
        self.video_size = None
        self.audio_frames = 0
        self.audio_peak_rms = 0.0
        self.audio_voiced_frames = 0
        self.audio_silent_streak = 0
        self.frame_waiters = []
        self.consumers = []
        self.last_stats = None
        self.negotiations_answered = 0
        self.remote_directions = []
        self.tones = []
        self.tone_ends = set()
        self.tone_waiters = []

    def describe(self):
        return {
            "room": self.room,
            "call_id": self.call_id,
            "party_id": self.party_id,
            "role": self.role,
            "phase": self.phase,
            "remote_party": self.remote_party,
            "end_reason": self.end_reason,
            "negotiations_answered": self.negotiations_answered,
            "remote_directions": self.remote_directions,
        }


class PipeTransport:
    """Call events leave as ``signal`` lines; Fabric's arrive through ``deliver``."""

    async def send(self, room, event_type, content):
        emit({"event": "signal", "data": {"room": room, "type": event_type, "content": content}})


class MatrixTransport:
    """Call events go through the nio base peer's client."""

    def __init__(self, nio_peer):
        self.nio_peer = nio_peer

    async def send(self, room, event_type, content):
        await self.nio_peer.cmd_send_event({"room": room, "type": event_type, "content": content})


class CallPeer:
    """The call machine and its command table."""

    def __init__(self, user, transport, nio_peer=None):
        self.user = user
        self.transport = transport
        self.nio_peer = nio_peer
        self.lock = asyncio.Lock()
        self.call = None
        self.history = []
        self.auto_answer = True
        self.send_video = True
        self.describe_streams = False
        self.accept_tones = False
        self.trickle = False
        self.commands = {name[4:]: getattr(self, name) for name in dir(self) if name.startswith("cmd_")}

    # Commands

    async def dispatch(self, name, args):
        handler = self.commands.get(name)
        if handler is not None:
            return await handler(args)
        if self.nio_peer is not None:
            result = await self.nio_peer.call(name, args)
            if name == "login":
                import nio

                self.user = self.nio_peer.client.user_id
                self.nio_peer.client.add_event_callback(self._on_matrix_event, nio.Event)
            return result
        raise PeerError("unknown_command", f"unknown command {name!r}")

    async def cmd_configure(self, args):
        """Sets whether invites are answered at once, whether the answer sends video, and whether the invites, answers
        and negotiations this peer sends describe its streams in ``sdp_stream_metadata`` (each ``a=msid`` stream of
        its local description as ``m.usermedia``), which Fabric needs before it offers sharing during a call."""
        self.auto_answer = bool(args.get("auto_answer", self.auto_answer))
        self.send_video = bool(args.get("send_video", self.send_video))
        self.describe_streams = bool(args.get("describe_streams", self.describe_streams))
        self.trickle = bool(args.get("trickle", self.trickle))
        if args.get("accept_tones") and not self.accept_tones:
            self.accept_tones = True
            ToneReader.install(self._tone_packet)
        return {
            "auto_answer": self.auto_answer,
            "send_video": self.send_video,
            "describe_streams": self.describe_streams,
            "accept_tones": self.accept_tones,
            "trickle": self.trickle,
        }

    async def cmd_call(self, args):
        async with self.lock:
            return await self._place(args["room"], args.get("call_id") or random_token(24), args)

    async def cmd_glare_invite(self, args):
        """Places a call with a chosen ``call_id``; the test delivers it while Fabric's own invite is out."""
        async with self.lock:
            return await self._place(args["room"], args["call_id"], args)

    async def cmd_answer(self, args):
        async with self.lock:
            call = self._current(args)
            if call.phase != "ringing":
                raise PeerError("bad_state", f"no presented invite (phase {call.phase})")
            await self._answer(call)
            return call.describe()

    async def cmd_reject(self, args):
        async with self.lock:
            call = self._current(args)
            await self._send(call, "m.call.reject", {})
            await self._end(call, "rejected")
            return call.describe()

    async def cmd_hangup(self, args):
        async with self.lock:
            call = self._current(args)
            await self._send(call, "m.call.hangup", {"reason": args.get("reason", "user_hangup")})
            await self._end(call, "local_hangup")
            return call.describe()

    async def cmd_negotiate(self, args):
        """Sends an ``m.call.negotiate`` offer in the connected call: ``ice_restart`` asks for new ICE credentials,
        ``direction`` (``sendonly``, ``inactive``, ``sendrecv``, ``recvonly``) is set on every transceiver first, as
        WebRTC's hold does, and ``add_video`` adds a video track carrying the frame counter.

        Only in a call this peer placed: aiortc builds every later offer with the RTP header extension IDs of its own
        first offer, so in a call it answered they would reassign the IDs the other side offered, which RFC 8285
        forbids within a session and WebRTC refuses."""
        async with self.lock:
            call = self._current(args)
            if call.pc is None or call.phase in ("new", "ringing", "ended"):
                raise PeerError("bad_state", f"no established call (phase {call.phase})")
            if call.role != "caller":
                raise PeerError("unsupported", "aiortc renegotiates only the calls it placed (header extension IDs)")
            if args.get("add_video"):
                call.pc.addTrack(CounterVideoTrack())
            direction = args.get("direction")
            if direction is not None:
                if direction not in ("sendrecv", "sendonly", "recvonly", "inactive"):
                    raise PeerError("bad_argument", f"unknown direction {direction!r}")
                for transceiver in call.pc.getTransceivers():
                    transceiver.direction = direction
            if args.get("ice_restart"):
                restart = getattr(call.pc, "restartIce", None)
                if restart is None:
                    raise PeerError("unsupported", "this aiortc cannot restart ICE")
                restart()
            offer = await call.pc.createOffer()
            await call.pc.setLocalDescription(offer)
            local = call.pc.localDescription
            await self._send(
                call,
                "m.call.negotiate",
                {"description": {"type": local.type, "sdp": local.sdp}, "lifetime": args.get("lifetime_ms", INVITE_LIFETIME_MS)},
            )
            return call.describe()

    async def cmd_cut_route(self, args):
        """Drops every ICE datagram from now on, both ways."""
        RouteCut.install()
        RouteCut.cut = True
        return {"route": "cut"}

    async def cmd_restore_route(self, args):
        """Lets ICE datagrams through again."""
        RouteCut.cut = False
        return {"route": "open"}

    async def cmd_deliver(self, args):
        await self.on_signal(args["room"], args["sender"], args["type"], args["content"], args.get("age_ms"))
        return {}

    async def cmd_state(self, args):
        return {
            "user": self.user,
            "call": None if self.call is None else self.call.describe(),
            "history": [call.describe() for call in self.history],
        }

    async def cmd_expect_video_frames(self, args):
        """Answers once the current call received ``count`` frames whose counter reads, or fails when the call ends first.

        There is no deadline: the answer is the event the test waits for, and a wait that never ends is a hang the
        test run's guard reports (docs/TESTING.md section 2).
        """
        call = self._current(args)
        count = int(args.get("count", 10))
        if len(call.video_counters) < count:
            waiter = asyncio.get_running_loop().create_future()
            call.frame_waiters.append((count, waiter))
            await waiter
        return {
            "frames": call.video_frames,
            "counters": call.video_counters[:count],
            "width": call.video_size[0],
            "height": call.video_size[1],
        }

    async def cmd_expect_tones(self, args):
        """Answers with the tones the current call received once there are ``count`` of them, or fails when the call
        ends first. There is no deadline, as for ``expect_video_frames``."""
        call = self._current(args)
        count = int(args.get("count", 1))
        if len(call.tones) < count:
            waiter = asyncio.get_running_loop().create_future()
            call.tone_waiters.append((count, waiter))
            await waiter
        return {"tones": "".join(call.tones)}

    def _tone_packet(self, ssrc, timestamp, payload):
        """One RFC 4733 packet: event code, then the E bit, then the duration. A tone counts at its first end packet;
        the repeats of that end, with the same RTP timestamp, count no more."""
        call = self.call
        if call is None or call.phase == "ended" or len(payload) < 4:
            return
        event, flags = payload[0], payload[1]
        if not flags & 0x80 or (ssrc, timestamp) in call.tone_ends:
            return
        call.tone_ends.add((ssrc, timestamp))
        call.tones.append(TONE_EVENTS.get(event, "?"))
        emit({"event": "tone_heard", "data": {"call_id": call.call_id, "count": len(call.tones)}})
        for count, waiter in list(call.tone_waiters):
            if len(call.tones) >= count and not waiter.done():
                waiter.set_result(True)
                call.tone_waiters.remove((count, waiter))

    async def cmd_stats(self, args):
        call = self._current(args)
        if call.pc is not None and call.phase != "ended":
            call.last_stats = await self._stats(call)
        return call.last_stats or {}

    # Signals

    async def _on_matrix_event(self, room, event):
        source = getattr(event, "source", {}) or {}
        event_type = source.get("type", "")
        if not event_type.startswith("m.call."):
            return
        age = (source.get("unsigned") or {}).get("age")
        await self.on_signal(room.room_id, source.get("sender"), event_type, source.get("content") or {}, age)

    async def on_signal(self, room, sender, event_type, content, age_ms=None):
        async with self.lock:
            if sender == self.user:
                return
            try:
                await self._signal(room, sender, event_type, content, age_ms)
            except Exception:
                LOG.exception("signal %s failed", event_type)
                raise

    async def _signal(self, room, sender, event_type, content, age_ms):
        call_id = content.get("call_id")
        call = self.call
        current = call is not None and call.room == room and call.call_id == call_id and call.phase != "ended"
        if event_type == "m.call.invite":
            await self._invited(room, sender, content, age_ms)
        elif not current:
            LOG.info("ignoring %s for call %s", event_type, call_id)
        elif event_type == "m.call.answer":
            if call.role == "caller" and call.phase == "inviting":
                call.remote_party = content.get("party_id")
                call.remote_user = sender
                await call.pc.setRemoteDescription(description(content["answer"]))
                await self._send(call, "m.call.select_answer", {"selected_party_id": call.remote_party})
                self._phase(call, "connecting")
                await self._flush_candidates(call)
        elif event_type == "m.call.candidates":
            call.pending_candidates.extend(content.get("candidates", []))
            await self._flush_candidates(call)
        elif event_type == "m.call.select_answer":
            if call.role == "callee" and content.get("selected_party_id") != call.party_id:
                await self._end(call, "answered_elsewhere")
        elif event_type in ("m.call.hangup", "m.call.reject"):
            await self._end(call, content.get("reason", "user_hangup") if event_type == "m.call.hangup" else "rejected")
        elif event_type == "m.call.negotiate":
            lifetime = content.get("lifetime", 0)
            if age_ms is not None and age_ms >= lifetime:
                LOG.info("ignoring an expired negotiation of call %s", call_id)
                return
            remote = content["description"]
            await call.pc.setRemoteDescription(description(remote))
            call.remote_directions = section_directions(remote["sdp"])
            if remote["type"] == "offer":
                answer = await call.pc.createAnswer()
                await call.pc.setLocalDescription(answer)
                local = call.pc.localDescription
                call.negotiations_answered += 1
                await self._send(
                    call,
                    "m.call.negotiate",
                    {"description": {"type": local.type, "sdp": local.sdp}, "lifetime": INVITE_LIFETIME_MS},
                )

    async def _invited(self, room, sender, content, age_ms):
        lifetime = content.get("lifetime", 0)
        if age_ms is not None and age_ms >= lifetime:
            return
        invitee = content.get("invitee")
        if invitee is not None and invitee != self.user:
            return
        call = self.call
        if call is not None and call.phase != "ended":
            if call.room == room and call.role == "caller" and call.phase == "inviting":
                if content["call_id"].encode() < call.call_id.encode():
                    LOG.info("glare: incoming %s wins over own %s", content["call_id"], call.call_id)
                    await self._send(call, "m.call.hangup", {"reason": "user_hangup"})
                    await self._end(call, "glare_lost")
                    incoming = self._present(room, sender, content)
                    await self._answer(incoming)
                else:
                    LOG.info("glare: own %s wins over incoming %s", call.call_id, content["call_id"])
            return
        incoming = self._present(room, sender, content)
        if self.auto_answer:
            await self._answer(incoming)

    def _present(self, room, sender, content):
        call = Call(room, content["call_id"], random_token(8), "callee")
        call.remote_party = content.get("party_id")
        call.remote_user = sender
        call.offer = content["offer"]
        self.call = call
        self._phase(call, "ringing")
        return call

    # Media

    async def _place(self, room, call_id, args):
        if self.call is not None and self.call.phase != "ended":
            raise PeerError("busy", f"call {self.call.call_id} is {self.call.phase}")
        call = Call(room, call_id, random_token(8), "caller")
        self.call = call
        call.pc = self._peer_connection(call)
        call.pc.addTrack(ToneTrack())
        if args.get("video", True):
            call.pc.addTrack(CounterVideoTrack())
        offer = await call.pc.createOffer()
        await call.pc.setLocalDescription(offer)
        local = call.pc.localDescription
        sdp, trickled = self._signalled(local.sdp)
        content = {
            "lifetime": args.get("lifetime_ms", INVITE_LIFETIME_MS),
            "offer": {"type": local.type, "sdp": sdp},
        }
        if args.get("invitee"):
            content["invitee"] = args["invitee"]
        await self._send(call, "m.call.invite", content)
        self._phase(call, "inviting")
        await self._trickle(call, trickled)
        return call.describe()

    async def _answer(self, call):
        call.pc = self._peer_connection(call)
        await call.pc.setRemoteDescription(description(call.offer))
        for transceiver in call.pc.getTransceivers():
            if transceiver.kind == "audio":
                transceiver.sender.replaceTrack(ToneTrack())
                transceiver.direction = "sendrecv"
            elif transceiver.kind == "video" and self.send_video:
                transceiver.sender.replaceTrack(CounterVideoTrack())
                transceiver.direction = "sendrecv"
            elif transceiver.kind == "video":
                transceiver.direction = "recvonly"
        answer = await call.pc.createAnswer()
        await call.pc.setLocalDescription(answer)
        local = call.pc.localDescription
        sdp, trickled = self._signalled(local.sdp)
        await self._send(call, "m.call.answer", {"answer": {"type": local.type, "sdp": sdp}})
        self._phase(call, "connecting")
        await self._trickle(call, trickled)
        await self._flush_candidates(call)

    def _signalled(self, sdp):
        """The description to send for the local ``sdp`` and the candidates to trickle after it: ``sdp`` itself and none
        unless ``trickle`` is set, else ``sdp`` without its ``a=candidate`` and ``a=end-of-candidates`` lines and, per
        media section in order, ``(mid, index, [candidate lines])``."""
        if not self.trickle:
            return sdp, []
        kept, sections = [], []
        for line in sdp.splitlines():
            if line.startswith("m="):
                sections.append({"mid": None, "index": len(sections), "lines": []})
            elif sections and line.startswith("a=mid:"):
                sections[-1]["mid"] = line[len("a=mid:"):]
            if line.startswith("a=candidate:"):
                sections[-1]["lines"].append(line[2:])
                continue
            if line.startswith("a=end-of-candidates"):
                continue
            kept.append(line)
        return "\r\n".join(kept) + "\r\n", [(section["mid"], section["index"], section["lines"]) for section in sections]

    async def _trickle(self, call, trickled):
        """Sends ``trickled`` (``_signalled``) in ``m.call.candidates`` events, one per media section with candidates,
        the last also carrying the end-of-candidates marker."""
        events = [
            [{"candidate": line, "sdpMid": mid, "sdpMLineIndex": index} for line in lines]
            for mid, index, lines in trickled
            if lines
        ]
        if not events:
            return
        last_mid, last_index, _ = [item for item in trickled if item[2]][-1]
        events[-1].append({"candidate": "", "sdpMid": last_mid, "sdpMLineIndex": last_index})
        for candidates in events:
            await self._send(call, "m.call.candidates", {"candidates": candidates})

    def _peer_connection(self, call):
        pc = RTCPeerConnection(RTCConfiguration(iceServers=[]))

        @pc.on("track")
        def on_track(track):
            consumer = asyncio.ensure_future(self._consume(call, track))
            call.consumers.append(consumer)

        @pc.on("connectionstatechange")
        async def on_state():
            if call.phase == "ended":
                return
            if pc.connectionState == "connected":
                self._phase(call, "connected")
            elif pc.connectionState == "failed":
                async with self.lock:
                    if call.phase != "ended":
                        await self._send(call, "m.call.hangup", {"reason": "ice_failed"})
                        await self._end(call, "ice_failed")

        return pc

    async def _consume(self, call, track):
        while True:
            try:
                frame = await track.recv()
            except MediaStreamError:
                return
            if track.kind == "video":
                self._video_frame(call, frame)
            else:
                self._audio_frame(call, frame)

    def _video_frame(self, call, frame):
        call.video_frames += 1
        if frame.format.name != "yuv420p":
            frame = frame.reformat(format="yuv420p")
        luma = frame.planes[0]
        counter = frame_code.read_luma(bytes(luma), frame.width, frame.height, luma.line_size)
        if counter is None:
            return
        call.video_counters.append(counter)
        call.video_size = (frame.width, frame.height)
        for count, waiter in list(call.frame_waiters):
            if len(call.video_counters) >= count and not waiter.done():
                waiter.set_result(True)
                call.frame_waiters.remove((count, waiter))

    def _audio_frame(self, call, frame):
        call.audio_frames += 1
        name = frame.format.name
        data = bytes(frame.planes[0])
        if name.startswith("s16"):
            samples = array.array("h", data)
            scale = 32768.0
        elif name.startswith("flt"):
            samples = array.array("f", data)
            scale = 1.0
        else:
            return
        if samples:
            rms = math.sqrt(sum(float(s) * float(s) for s in samples) / len(samples)) / scale
            call.audio_peak_rms = max(call.audio_peak_rms, rms)
            if rms > 0.015:
                call.audio_silent_streak = 0
                call.audio_voiced_frames += 1
                if call.audio_voiced_frames == AUDIO_HEARD_FRAMES:
                    emit({"event": "audio_heard", "data": {"call_id": call.call_id, "frames": call.audio_voiced_frames}})
            else:
                call.audio_silent_streak += 1

    async def _flush_candidates(self, call):
        if call.pc is None or call.pc.remoteDescription is None:
            return
        pending, call.pending_candidates = call.pending_candidates, []
        for item in pending:
            line = item.get("candidate", "")
            if not line:
                await call.pc.addIceCandidate(None)
                continue
            if line.startswith("a="):
                line = line[2:]
            if line.startswith("candidate:"):
                line = line[len("candidate:"):]
            candidate = candidate_from_sdp(line)
            candidate.sdpMid = item.get("sdpMid")
            candidate.sdpMLineIndex = item.get("sdpMLineIndex")
            await call.pc.addIceCandidate(candidate)

    async def _stats(self, call):
        report = await call.pc.getStats()
        inbound = {"audio": 0, "video": 0}
        outbound = {"audio": 0, "video": 0}
        for entry in report.values():
            if entry.type == "inbound-rtp":
                inbound[entry.kind] = inbound.get(entry.kind, 0) + entry.packetsReceived
            elif entry.type == "outbound-rtp":
                outbound[entry.kind] = outbound.get(entry.kind, 0) + entry.packetsSent
        transceivers = [
            {"kind": t.kind, "direction": t.direction, "current_direction": t.currentDirection}
            for t in call.pc.getTransceivers()
        ]
        return {
            "inbound_packets": inbound,
            "outbound_packets": outbound,
            "transceivers": transceivers,
            "video_frames": call.video_frames,
            "readable_video_frames": len(call.video_counters),
            "audio_frames": call.audio_frames,
            "audio_peak_rms": call.audio_peak_rms,
            "audio_voiced_frames": call.audio_voiced_frames,
            "audio_silent_streak": call.audio_silent_streak,
        }

    # State

    async def _send(self, call, event_type, content):
        body = {"call_id": call.call_id, "party_id": call.party_id, "version": "1", **content}
        described = event_type in ("m.call.invite", "m.call.answer", "m.call.negotiate")
        if self.describe_streams and described and call.pc is not None and call.pc.localDescription is not None:
            body["sdp_stream_metadata"] = stream_metadata(call.pc.localDescription.sdp)
        await self.transport.send(call.room, event_type, body)

    def _phase(self, call, phase):
        call.phase = phase
        emit({"event": "call_state", "data": call.describe()})

    async def _end(self, call, reason):
        if call.phase == "ended":
            return
        call.end_reason = reason
        if call.pc is not None:
            try:
                call.last_stats = await self._stats(call)
            except Exception:
                LOG.exception("final stats failed")
            await call.pc.close()
        for consumer in call.consumers:
            consumer.cancel()
        for _, waiter in call.frame_waiters + call.tone_waiters:
            if not waiter.done():
                waiter.set_exception(PeerError("ended", f"call ended: {reason}"))
        call.frame_waiters = []
        call.tone_waiters = []
        self.history.append(call)
        self._phase(call, "ended")

    def _current(self, args):
        wanted = args.get("call_id")
        if wanted is not None:
            for call in [self.call, *reversed(self.history)]:
                if call is not None and call.call_id == wanted:
                    return call
            raise PeerError("unknown_call", f"no call {wanted}")
        if self.call is None:
            raise PeerError("no_call", "no call yet")
        return self.call

    async def close(self):
        if self.call is not None and self.call.phase != "ended":
            await self._end(self.call, "peer_shutdown")
        if self.nio_peer is not None:
            await self.nio_peer.close()


def description(value):
    return RTCSessionDescription(sdp=value["sdp"], type=value["type"])


def section_directions(sdp):
    """The media sections of ``sdp`` as ``kind:direction`` strings, in order (``sendrecv`` when a section names none)."""
    sections = []
    for line in sdp.splitlines():
        if line.startswith("m="):
            sections.append([line[2:].split(" ")[0], "sendrecv"])
        elif sections and line in ("a=sendrecv", "a=sendonly", "a=recvonly", "a=inactive"):
            sections[-1][1] = line[2:]
    return [f"{kind}:{direction}" for kind, direction in sections]


def stream_metadata(sdp):
    """``sdp_stream_metadata`` naming every ``a=msid`` stream of ``sdp`` as ``m.usermedia``, in order."""
    streams = {}
    for line in sdp.splitlines():
        if line.startswith("a=msid:"):
            stream = line[len("a=msid:"):].split(" ")[0]
            if stream and stream != "-":
                streams.setdefault(stream, {"purpose": "m.usermedia"})
    return streams


def random_token(length):
    alphabet = string.ascii_letters + string.digits
    return "".join(secrets.choice(alphabet) for _ in range(length))


def load_nio_peer_module():
    path = HERE.parent / "nio" / "peer.py"
    spec = importlib.util.spec_from_file_location("nio_base_peer", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


async def serve(peer):
    reader = asyncio.StreamReader(limit=1024**3)
    loop = asyncio.get_running_loop()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
    pending = set()

    async def handle(message):
        identifier = message.get("id")
        try:
            result = await peer.dispatch(message["cmd"], message.get("args") or {})
            emit({"id": identifier, "ok": True, "result": result})
        except PeerError as error:
            emit({"id": identifier, "ok": False, "error": error.describe()})
        except Exception as error:  # reported to the test; one bad command never stops the peer
            LOG.exception("command failed")
            emit({"id": identifier, "ok": False, "error": {"kind": type(error).__name__, "message": str(error)}})

    while True:
        line = await reader.readline()
        if not line:
            break
        try:
            message = json.loads(line)
            command = message["cmd"]
        except (ValueError, KeyError, TypeError):
            emit({"id": None, "ok": False, "error": {"kind": "bad_request", "message": "not a command line"}})
            continue
        if command == "shutdown":
            emit({"id": message.get("id"), "ok": True, "result": {}})
            break
        task = asyncio.create_task(handle(message))
        pending.add(task)
        task.add_done_callback(pending.discard)
    for task in list(pending):
        task.cancel()
    await peer.close()


def main():
    logging.basicConfig(stream=sys.stderr, level=logging.INFO, format="%(asctime)s %(name)s %(message)s")
    parser = argparse.ArgumentParser()
    parser.add_argument("--user", default="@callpeer:fabric.test")
    parser.add_argument("--transport", choices=["pipe", "matrix"], default="pipe")
    parser.add_argument("--store")
    arguments = parser.parse_args()
    if arguments.transport == "pipe":
        asyncio.run(serve(CallPeer(arguments.user, PipeTransport())))
        return
    with tempfile.TemporaryDirectory(prefix="call-peer-") as scratch:
        # This process hosts its one nio peer itself (no peer host): the peer's events leave through this
        # process's own output, named after the user it signals as.
        nio_peer = load_nio_peer_module().Peer(arguments.user, arguments.store or scratch, emit)
        asyncio.run(serve(CallPeer(arguments.user, MatrixTransport(nio_peer), nio_peer)))


if __name__ == "__main__":
    main()
