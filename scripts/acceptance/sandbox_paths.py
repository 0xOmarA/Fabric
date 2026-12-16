"""The comparison sandbox shares state and captures across linked checkouts."""
import subprocess
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
MAIN = REPO
if (REPO / '.git').is_file():
    common = subprocess.check_output(
        ['/usr/bin/git', '-C', str(REPO), 'rev-parse', '--path-format=absolute', '--git-common-dir'], text=True)
    MAIN = Path(common.strip()).parent

ROOT = MAIN / '.build' / 'slack-match'
SANDBOX = ROOT / 'sandbox'
DEFAULT_INSTANCE = 147


def state_folder(instance: int) -> Path:
    """The original instance keeps its folder. Other instances have numbered subfolders."""
    return SANDBOX if instance == DEFAULT_INSTANCE else SANDBOX / str(instance)
