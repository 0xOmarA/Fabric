"""Row F1 moved to rows_f1_f2.py. This file declares no rows and stays, empty, on purpose.

A checkout that takes this folder from develop with `git checkout develop -- scripts/acceptance` does not delete files
develop has deleted, so an older copy of this file (which declared F1) survived there and the runner stopped with
"row F1 is declared twice". With this file present, that command overwrites the old copy. Take the folder with
`git checkout --no-overlay develop -- scripts/acceptance`, which also removes what develop removed.
"""
