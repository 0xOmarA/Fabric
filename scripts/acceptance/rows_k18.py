"""K18. Create Identity pressed after the server recovered from a minute of errors makes the identity within seconds, never
after the identity setup's own pause (create-identity-tries-at-once; row K11's failure in the gate of 2026-11-18: the
press said "Working…" for 60 s and gave up while the setup sat out a pause of up to two minutes).

The row's proxy refuses alice's cross-signing upload (502, a server that cannot take it now) from sign-in on, so the
app's identity setup after sign-in fails and backs off, its pauses doubling. After 70 s of refusals (the setup's tries
and their times are noted) the row opens Settings › Privacy & security, waits for Create Identity, lets the upload
through and presses Create Identity at once (through Accessibility; the copy never comes forward), answering the
password sheet if the press asks for it. The judgement: the server holds alice's master key within 15 s of the press,
while the setup's own next try is still tens of seconds away. A key that arrived before the press (the setup's own try
fell between the release and the press) leaves the row unjudged: NOT RUN, never a pass.

On develop 4ddd5c3ea2 (2026-11-18 23:12) the identity was on the server 0.0 s after the press. On develop just before
the fix merged (ced02d0954, 23:17) the press made no identity in 15 s: the app's last refused try was at 51.9 s, the
press at 70.5 s, and Settings showed the button disabled.
"""

from __future__ import annotations

import time
from typing import Any, Dict, List, Optional

import kit
import rows_a4_a5 as a5
import rows_b12 as b12
import rows_reach_others as reach
import steps
from kit import Fail, Row, row

# How long the upload is refused before Settings is opened: a minute of errors, as in the gate's failure.
REFUSED_FOR = 70.0
# How soon after the press the identity must be on the server.
BOUND = 15.0


def tries(arrived: List[tuple], start: float) -> List[float]:
    """The times, in seconds from `start`, at which the app sent its identity upload (`Refuser.arrived` entries)."""
    return [round(at - start, 1) for at, _method, path, *_ in arrived if reach.IDENTITY_UPLOAD in path]


@row("K18", "Create Identity pressed after the server recovered from a minute of errors makes the identity within seconds",
     unlocked=True)
def k18(t: Row) -> None:
    server = t.server()
    proxy = b12.Recorder(t, server.url)
    held = reach.Refuser(t, proxy.url, [reach.IDENTITY_UPLOAD])
    alice = server.register("alice")
    app = t.launch(agent=False)
    steps.sign_in(t, app, b12.Endpoint(held.url), alice)
    signed_in = time.monotonic()
    t.wait(f"{REFUSED_FOR:g} s of refused identity uploads", lambda: time.monotonic() - signed_in >= REFUSED_FOR or None,
           REFUSED_FOR + 10, interval=2.0)
    with held.lock:
        before = tries(held.arrived, signed_in)
    t.note(f"the app sent its identity upload at {before} s after sign-in, each refused 502 ({len(held.refused)} refused)")
    t.check(reach.master_key(alice) is None, "the account has no cross-signing identity on the server yet")
    if len(before) < 3:
        raise Fail(f"the app tried its identity upload only {len(before)} times in {REFUSED_FOR:g} s of server errors "
                   f"({before}): the row cannot reach a setup that waits out a long pause")

    reach.open_settings_pane(t, app, "Privacy & security")
    listed = reach.autofill_texts(app.tree())
    t.check(not listed, kit.AUTOFILL_CLEAR if not listed else f"the system's AutoFill list is up in the copy's window tree: {listed}")
    button = t.wait("Create Identity, enabled", lambda: (lambda b: b if b and b.get("enabled", True) else None)(
        kit.find_named(app.tree(), "AXButton", "Create Identity")), 90)
    held.release()
    released = time.monotonic()
    app.press(f"path={button['path']}")
    pressed = time.monotonic()
    answered: List[float] = []

    def identity() -> Optional[Dict[str, Any]]:
        field = reach.secure_field(app)
        if field is not None and not answered:
            kit.refuse_autofill(app, "while the password sheet is up")
            app.set(f"path={field['path']}", alice.password)
            a5.press_any(t, app, ["Continue", "Confirm", "Sign In"], 15)
            answered.append(round(time.monotonic() - pressed, 1))
        return reach.master_key(alice)

    try:
        key = t.wait(f"alice's master key on the server within {BOUND:g} s of the press", identity, BOUND, interval=0.5)
    except Fail:
        with held.lock:
            after = tries(held.arrived, signed_in)
        shown = reach.identity_view(app)
        raise Fail(f"APP FAULT: Create Identity pressed {pressed - released:.1f} s after the server took uploads again made "
                   f"no identity in {BOUND:g} s; the app's identity uploads came at {after} s after sign-in (the press at "
                   f"{pressed - signed_in:.1f} s); password sheet answered at {answered or 'never'}; Settings shows "
                   f"{shown['texts'][:6]}, the button {'gone' if shown['button'] is None else 'enabled' if shown['button'] else 'disabled'}") from None
    took = time.monotonic() - pressed
    with held.lock:
        after = tries(held.arrived, signed_in)
        through = [round(at - signed_in, 1) for at, _m, path, *_ in held.forwarded if reach.IDENTITY_UPLOAD in path]
    first = through[0] if through else None
    t.note(f"the identity was on the server {took:.1f} s after the press (released {pressed - released:.1f} s before "
           f"it); uploads at {after} s after sign-in, the first let through at {first} s; password sheet answered at "
           f"{answered or 'never'} s; master key {list((key.get('keys') or {}).values())[:1]}")
    if first is not None and first < pressed - signed_in:
        raise kit.Skip(f"the setup's own upload went through at {first} s, before the press at "
                       f"{pressed - signed_in:.1f} s: the press was not judged")
    t.wait("the Create Identity sheets to be gone", lambda: reach.secure_field(app) is None, 30)
