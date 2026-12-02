"""A mention identifies its recipient before they join the conversation."""
from kit import Fail, Row, row
from rows_b4_b5 import COMPOSER, press_send, setup, wait_sent


@row("B56", "Mention an invitee and people outside the room, then read their IDs on the server")
def b56(t: Row) -> None:
    server, author, owner, app = setup(t, "Mention review")
    pending = server.register("pendingreviewer")
    outside = server.register("directoryreviewer")
    exact = server.register("addressreviewer")
    owner.invite(t.room, pending.user_id)
    # Give the account an existing contact in a different room. The current room has never invited them.
    contact = author.create_room("Directory contacts", invite=[outside.user_id])
    outside.join(contact)
    outside.send_text(contact, "Contact in a different conversation")
    for recipient, typed, label in [(pending, "@pendingrev", "invited"), (outside, "@directoryrev", "other-room"),
                                   (exact, exact.user_id, "full-address")]:
        app.in_app_step("keys", COMPOSER, f"type the {label} mention in the room composer", "text:" + typed)

        def offered():
            return next((n for n in app.tree() if n.get("role") == "AXCell" and "AXPress" in n.get("actions", [])
                         and recipient.user_id.lower() in " ".join(n.get(k) or "" for k in ("title", "description", "value")).lower()), None)

        t.wait(f"a suggestion naming {recipient.user_id}", offered, 20)
        app.press_found(f"accept the {label} suggestion", offered)
        app.in_app_picture("mention-" + label, "the accepted mention in the room composer")
        press_send(t, app)
        sent = wait_sent(t, owner, author.user_id, "m.room.message", label,
                         lambda e: recipient.user_id in e.get("content", {}).get("m.mentions", {}).get("user_ids", []))
        content = sent["content"]
        if content["m.mentions"]["user_ids"] != [recipient.user_id] or recipient.user_id not in content.get("formatted_body", ""):
            raise Fail(f"the {label} mention sent an incorrect ID or link: {content}")
        if recipient.user_id in author.joined_members(t.room):
            raise Fail(f"the {label} recipient joined the test room")
        t.note(f"{label}: {sent['event_id']} names {recipient.user_id} in m.mentions and the formatted link")
