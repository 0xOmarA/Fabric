"""Run one codesign operation in the caller's logged-in macOS session."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import time
import uuid


def sign(arguments):
    domain = f"gui/{os.getuid()}"
    label = "app.fabric.codesign." + uuid.uuid4().hex
    service = f"{domain}/{label}"
    with tempfile.TemporaryDirectory(prefix="fabric-sign-") as folder:
        job = Path(folder) / "sign.plist"
        log = Path(folder) / "errors"
        job.write_bytes(plistlib.dumps({
            "Label": label,
            "ProgramArguments": ["/usr/bin/codesign", *arguments],
            "WorkingDirectory": os.getcwd(),
            "StandardErrorPath": str(log),
            "RunAtLoad": True,
        }))
        launchctl = "/bin/launchctl"
        if subprocess.call([launchctl, "bootstrap", domain, job]):
            return 1
        try:
            deadline = time.monotonic() + 90
            while time.monotonic() < deadline:
                state = subprocess.check_output([launchctl, "print", service], text=True)
                result = re.search(r"last exit code = (\d+)", state)
                if result and result[1] == "0":
                    return 0
                if result or "last terminating signal =" in state:
                    break
                time.sleep(0.1)
            if log.exists():
                print(log.read_text(errors="replace"), file=sys.stderr)
            return 1
        finally:
            subprocess.run([launchctl, "bootout", service], check=True)


if __name__ == "__main__":
    sys.exit(sign(sys.argv[1:]))
