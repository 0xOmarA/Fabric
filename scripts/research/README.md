# Failure research scripts

Scripts that produced `docs/research/`. They expect to live in `.tools/research/`
(copy them there): `harvest.py` fetches every issue and PR, `prepare.py` filters
and chunks them and builds `items.db`, `digest.py` writes per-domain digests,
and `show.py`, `refs.py` and `search.py` query the local corpus.
