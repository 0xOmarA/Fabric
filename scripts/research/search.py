#!/usr/bin/env python3
"""Regex search over every harvested issue/PR (title + body), all repos, all years.

Usage: search.py '<python regex>' [--repo owner/repo] [--issues|--prs] [--limit N] [--titles]
Prints matches sorted by signal (+1 + comments) with per-repo and per-year counts,
so you can see how widespread and how persistent a problem is.
--titles matches titles only (less noise).
"""
import argparse
import collections
import json
import os
import re
import sqlite3

parser = argparse.ArgumentParser()
parser.add_argument("pattern")
parser.add_argument("--repo")
parser.add_argument("--issues", action="store_true")
parser.add_argument("--prs", action="store_true")
parser.add_argument("--titles", action="store_true")
parser.add_argument("--limit", type=int, default=40)
args = parser.parse_args()

regex = re.compile(args.pattern, re.I)
db = sqlite3.connect(os.path.join(os.path.dirname(os.path.abspath(__file__)), "items.db"))
query = "SELECT repo, json FROM items" + (" WHERE repo = ?" if args.repo else "")
rows = db.execute(query, [args.repo] if args.repo else [])
hits = []
for repo, raw in rows:
    item = json.loads(raw)
    if args.issues and item["pr"] or args.prs and not item["pr"]:
        continue
    text = item["title"] if args.titles else item["title"] + "\n" + item["body"]
    if regex.search(text):
        hits.append((repo, item))

by_repo = collections.Counter(repo for repo, _ in hits)
by_year = collections.Counter(item["created"][:4] for _, item in hits)
print(f"{len(hits)} matches")
print("by repo:", ", ".join(f"{r.split('/')[1]}={c}" for r, c in by_repo.most_common()))
print("by year:", ", ".join(f"{y}={c}" for y, c in sorted(by_year.items())))
hits.sort(key=lambda h: h[1]["plus1"] + h[1]["comments"], reverse=True)
for repo, item in hits[: args.limit]:
    kind = ("PR" if item["pr"] else "I") + (":merged" if item["merged"] else "")
    print(
        f"{repo}#{item['n']}\t{kind}\t{item['state']}\t{item['created']}\t"
        f"+{item['plus1']}\tc{item['comments']}\t{item['title'][:110]}"
    )
