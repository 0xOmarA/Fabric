"""C13. A fresh profile starts with autocorrect off, both in Settings and in the message box."""

from __future__ import annotations

import kit
import rows_a10_b20 as b20
import rows_c10_c12 as composer
import steps
from kit import Row, row

SPELLING = "Correct spelling automatically"


@row("C13", "A fresh profile leaves a misspelling as typed and shows autocorrect off", unlocked=True)
def c13(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False)
    steps.sign_in(t, app, server, alice)
    steps.open_room(t, app, alice, bob, "Spelling check")
    composer.keys(app, "text:I saw teh", "space", "text:bird", "space")
    observed = "\n".join(line.get("text", "") for line in composer.lines(app))
    t.note(f"after typing and ending the misspelt word, the message box reads {observed!r}")

    b20.act(app, "menu", f"{kit.plist_value(t.bundle, 'CFBundleName')}/Settings…")
    app.wait_for("the Settings window's list of sections", 20, role="AXList", label="Settings sections")
    app.wait_for("the Messages & media section", 20, role="AXCell", exact="Messages & media")
    app.press("role=AXCell;exact=Messages & media")
    box = app.wait_for("the automatic spelling correction checkbox", 20, role="AXCheckBox", label=SPELLING)
    t.check(str(box.get("value")) == "0", f"“{SPELLING}” on a fresh profile reads {box.get('value')!r} (off is 0)")
    t.check(observed.rstrip() == "I saw teh bird", f"the composer keeps the misspelling and the words around it: {observed!r}")
