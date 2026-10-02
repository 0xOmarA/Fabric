#!/usr/bin/env python3
"""Find harvested items (usually fix PRs) that reference a given issue.

Usage: refs.py <owner/repo> <number>
Matches "#<n>" in same-repo items and "<owner/repo>#<n>" or the full issue URL
in any repo, so you can jump from a complaint to the change that fixed it.
"""
import json
import os
import sqlite3
import sys

db = sqlite3.connect(os.path.join(os.path.dirname(os.path.abspath(__file__)), "items.db"))
repo, n = sys.argv[1], sys.argv[2]
patterns = [f"{repo}#{n}", f"github.com/{repo}/issues/{n}", f"github.com/{repo}/pull/{n}"]
rows = db.execute(
    "SELECT repo, json FROM items WHERE (repo = ? AND json LIKE ?) OR " + " OR ".join("json LIKE ?" for _ in patterns),
    [repo, f"%#{n}%"] + [f"%{p}%" for p in patterns],
).fetchall()
for r, raw in rows:
    i = json.loads(raw)
    if r == repo and i["n"] == int(n):
        continue
    body = i["body"]
    hit = any(p in body or p in i["title"] for p in patterns) or (r == repo and (f"#{n} " in body + " " or f"#{n}\n" in body or f"#{n})" in body or f"#{n}," in body or f"#{n}." in body))
    if not hit:
        continue
    kind = ("PR merged" if i["merged"] else "PR") if i["pr"] else "issue"
    print(f"{r}#{i['n']} [{kind} {i['state']} {i['created']}] {i['title']}")
