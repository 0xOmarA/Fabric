# os.system("open " + path) in a comment opens nothing.
import os
import subprocess

MEASURES = ("holds", "open", "parked")


def launch(path):
    subprocess.run(["open", "-g", "-a", "Terminal", path])
    subprocess.run(["/usr/bin/open", "-gn", path])
    os.system("open -g " + path)
    return {"open": launch}
