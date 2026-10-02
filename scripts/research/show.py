#!/usr/bin/env python3
"""Print harvested items (title, labels, counts, body) without hitting the API.

Usage: show.py <owner/repo> <number> [<number> ...]
For comments, use: gh issue view <n> -R <owner/repo> --comments
(or gh pr view <n> -R <owner/repo> --comments for PRs).
"""
import json
import os
import sqlite3
import sys

db = sqlite3.connect(os.path.join(os.path.dirname(os.path.abspath(__file__)), "items.db"))
repo = sys.argv[1]
for n in sys.argv[2:]:
    row = db.execute("SELECT json FROM items WHERE repo=? AND n=?", (repo, int(n))).fetchone()
    if not row:
        print(f"== {repo}#{n}: not found\n")
        continue
    i = json.loads(row[0])
    kind = "PR" if i["pr"] else "issue"
    print(f"== {repo}#{i['n']} [{kind} {i['state']} {i.get('reason') or ''}] {i['title']}")
    print(f"   https://github.com/{repo}/{'pull' if i['pr'] else 'issues'}/{i['n']}")
    print(f"   created {i['created']} closed {i['closed']} | +1 {i['plus1']} reactions {i['reactions']} comments {i['comments']}")
    print(f"   labels: {', '.join(i['labels'])}")
    print("   " + i["body"].replace("\n", "\n   ")[:4000])
    print()
