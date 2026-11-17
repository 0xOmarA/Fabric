"""G2: video and screen share, the part a suite bundle can show (docs/ACCEPTANCE.md G2). NOT PROVEN HERE, and left to the
owner with the shipping app: the camera and microphone prompts, a real camera picture, the system's screen picker,
screen capture and the denied-permission alerts. A `--suite gui` copy never opens a camera, microphone or screen and
never asks for access (`CaptureAccessPolicy.syntheticMicrophone`: the microphone is the silent device's tone, a camera
or screen plan becomes no video, and its screen picker refuses every present, so a pick answers unavailable at once:
`ScreenSharingActivity`), so no part here raises a prompt or shows a system window.

What it shows, each part against the aiortc call peer (`callpeer.py`) and the server:
- received video: aiortc calls with video, Join in the header answers; the call connects with aiortc sending video
  Fabric negotiated to receive, and Fabric sending none of its own (no camera). The picture Fabric draws is not read:
  its remote video view carries no accessibility element and nothing is logged per frame;
- a video call placed with no camera: Conversation › Start Video Call (the header's Call Options menu is built at the
  press and cannot be reached, and a row never pops a menu up; a menu command acts only while the copy is in front,
  which only a run with --may-come-forward allows, after ten minutes without input; otherwise this part is NOT RUN
  and the row counts as not run, never as passed);
  aiortc answers; the invite's offer and aiortc's stats show the call connected with audio both ways and no video
  from Fabric;
- Share My Screen in a connected call: the call window's Share My Screen ends without a share; nothing is negotiated
  for a screen, aiortc receives no video, the call stays connected, and the control still offers Share My Screen.
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional

import callpeer
import kit
import notify
import rows_g as grows
import rows_reach_others as ro
import steps
from kit import Fail, Row, row


def offer_sdp(event: Dict[str, Any]) -> str:
    return ((event.get("content") or {}).get("offer") or {}).get("sdp", "")


def video_lines(sdp: str) -> List[str]:
    """The `m=video` sections of `sdp`, each with its direction attribute ("m=video … | recvonly")."""
    found, current = [], None
    for line in sdp.splitlines():
        if line.startswith("m="):
            if current:
                found.append(current)
            current = line if line.startswith("m=video") else None
        elif current and line in ("a=sendrecv", "a=sendonly", "a=recvonly", "a=inactive"):
            current = f"{current} | {line[2:]}"
    if current:
        found.append(current)
    return found


def screenshare_negotiated(user: Any, room: str, sender: str) -> List[str]:
    """The call events `sender` sent in `room` that name a screen share (`m.screenshare` in sdp_stream_metadata)."""
    named = []
    for kind in ("invite", "answer", "negotiate"):
        for event in callpeer.call_events(user, room, kind):
            if event.get("sender") == sender and "m.screenshare" in str((event.get("content") or {}).get(
                    "sdp_stream_metadata") or ""):
                named.append(f"m.call.{kind} {event.get('event_id')}")
    return named


@row("G2", "Video, camera and microphone permission, screen share (the suite bundle's part)", unlocked=True)
def g2(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    # describe_streams: the peer names its streams (sdp_stream_metadata), without which Fabric offers no Share My Screen
    # during a call (FabricVoIP CallSessionPhase.controls: sharing needs a peer that describes its streams).
    peer = callpeer.start(t, server, bob, auto_answer=True, send_video=True, describe_streams=True)
    app = t.launch()
    grows.sign_in(t, app, server, alice)
    room = grows.call_room(t, app, alice, bob)
    parts = ro.Parts(t)

    def received_video() -> None:
        placed = peer.send("call", {"room": room, "video": True, "invitee": alice.user_id})
        call_id = placed["call_id"]
        app.wait_for("the header's Join", 15, role="AXButton", exact="Join")
        app.press("role=AXButton;exact=Join")
        callpeer.wait_phase(t, peer, "connected", 30, call_id)
        stats = t.wait("aiortc to have sent video in the call", lambda: (lambda s: s if s["outbound_packets"]["video"] > 0
                                                                          else None)(peer.send("stats")), 20)
        video = [x for x in stats["transceivers"] if x["kind"] == "video"]
        t.check(any(x.get("current_direction") in ("sendonly", "sendrecv") for x in video)
                and stats["inbound_packets"]["video"] == 0,
                f"aiortc's video call answered with Join: Fabric negotiated to receive aiortc's video (aiortc's video "
                f"transceivers {video}), aiortc sent {stats['outbound_packets']['video']} video packets, and Fabric sent "
                f"none of its own ({stats['inbound_packets']['video']} received by aiortc: a suite bundle has no camera); "
                f"the picture Fabric draws is not read here")
        peer.send("hangup", {"reason": "user_hangup", "call_id": call_id})
        callpeer.wait_phase(t, peer, "ended", 15, call_id)
        steps.wait_shows_anywhere(t, app, "The other person ended the call", 15)

    not_run: List[str] = []

    def placed_without_camera() -> None:
        before_invites = {e["event_id"] for e in callpeer.call_events(bob, room, "invite")}
        try:
            front = notify.raise_app(app.pid)
        except kit.MayNotComeForward as refusal:
            # Start Video Call is a menu command, which acts only with the copy in front.
            not_run.append(f"a video call placed with no camera: {refusal}")
            t.note(f"[a video call placed with no camera] {refusal}")
            return
        try:
            t.wait("the copy to be the frontmost application", lambda: notify.int_frontmost() == app.pid, 10)
            name = kit.plist_value(t.bundle, "CFBundleName")
            app.menu("Conversation/Start Video Call")
            invite = t.wait("Alice's m.call.invite for the video call", lambda: next(
                (e for e in callpeer.call_events(bob, room, "invite") if e["sender"] == alice.user_id
                 and e["event_id"] not in before_invites), None), 20)
        finally:
            notify.give_back(front)
        call_id = invite["content"]["call_id"]
        callpeer.wait_phase(t, peer, "connected", 30, call_id)
        stats = t.wait("audio both ways in the video call", lambda: (lambda s: s if s["inbound_packets"]["audio"] > 0
                                                                     and s["outbound_packets"]["audio"] > 0 else None)(
            peer.send("stats")), 30)
        t.check(stats["inbound_packets"]["video"] == 0,
                f"{name} › Conversation › Start Video Call sent m.call.invite {call_id} whose offer's video is "
                f"{video_lines(offer_sdp(invite)) or 'absent'}; aiortc answered and the call connected with audio both "
                f"ways ({stats['inbound_packets']['audio']} in, {stats['outbound_packets']['audio']} out at aiortc) and no "
                f"video from Fabric ({stats['inbound_packets']['video']} packets: no camera, so no picture sent)")
        app.wait_for("the call window's Leave Call", 15, role="AXButton", label="hangUp")
        app.press("role=AXButton;id=hangUp")
        callpeer.wait_phase(t, peer, "ended", 15, call_id)

    def share_screen() -> None:
        before_invites = {e["event_id"] for e in callpeer.call_events(bob, room, "invite")}
        grows.place_from_header(t, app)
        invite = t.wait("Alice's m.call.invite for the voice call", lambda: next(
            (e for e in callpeer.call_events(bob, room, "invite") if e["sender"] == alice.user_id
             and e["event_id"] not in before_invites), None), 20)
        call_id = invite["content"]["call_id"]
        callpeer.wait_phase(t, peer, "connected", 30, call_id)
        share = app.wait_for("the call window's Share My Screen", 15, role="AXButton", label="screenShare")
        before = peer.send("stats")
        app.press(f"path={share['path']};role=AXButton")
        settled = time.monotonic()
        t.wait("10 s after Share My Screen", lambda: time.monotonic() - settled > 10, 15, interval=1)
        after = peer.send("stats")
        named = screenshare_negotiated(bob, room, alice.user_id)
        control = app.find(role="AXButton", label="screenShare")
        failed = steps.shows_anywhere(app, "Couldn't share your screen")
        ended = peer.matching("call_state", lambda d: d.get("phase") == "ended" and d.get("call_id") == call_id)
        t.check(not named and after["inbound_packets"]["video"] == before["inbound_packets"]["video"] == 0 and not ended
                and control is not None and kit.name_of(control) == "Share My Screen",
                f"Share My Screen in the connected call ended without a share: nothing named a screen share "
                f"({named or 'no event'}), aiortc received {after['inbound_packets']['video']} video packets, the call "
                f"is still connected ({'ENDED' if ended else 'not ended'}), the control reads "
                f"“{kit.name_of(control or {})}”; the window {'says' if failed else 'does not say'} “Couldn't share your "
                f"screen”")
        app.press("role=AXButton;id=hangUp")
        callpeer.wait_phase(t, peer, "ended", 15, call_id)

    parts.run("received video", received_video)
    parts.run("a video call placed with no camera", placed_without_camera)
    parts.run("Share My Screen", share_screen)
    parts.end()
    if not_run:
        # Never a pass while a part did not run: the row counts as not run, saying which part and why.
        raise kit.Skip(f"{'; '.join(not_run)}; the parts that ran passed (received video, Share My Screen)")
