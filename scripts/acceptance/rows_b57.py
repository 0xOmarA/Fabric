"""A Tab pressed during a new mention lookup cannot insert a candidate for an earlier prefix."""
import backends
from kit import Row, row
from rows_b4_b5 import COMPOSER, press_send, setup, wait_sent


@row("B57", "Changing a mention prefix before Tab preserves the typed address")
def b57(t: Row) -> None:
    _, alice, bob, app = setup(t, "Mention keyboard selection")
    app.ax("keys", COMPOSER, "text:@bo", backend=backends.IN_APP)
    t.wait("Bob in the member suggestions", lambda: app.find(role="AXCell", label=bob.user_id), 15)
    # Both keys reach the native window before its main actor can apply a response for the new prefix.
    app.ax("keys", COMPOSER, "text:zx", "tab", backend=backends.IN_APP)
    app.in_app_picture("mention-after-tab", "the draft after typing a different prefix and pressing Tab")
    press_send(t, app)
    sent = wait_sent(t, bob, alice.user_id, "m.room.message", "the draft after Tab", lambda _: True)
    content = sent["content"]
    t.check(content["body"] == "@bozx" and not content.get("m.mentions", {}).get("user_ids"),
            f"the other account received {content['body']!r} with mentions {content.get('m.mentions')}")
