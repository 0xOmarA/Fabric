# subprocess.run(["open", "-a", "Terminal", path]) in a comment opens nothing.
import os
import subprocess


def launch(path):
    subprocess.run(["open", "-a", "Terminal", path])
    subprocess.run(["/usr/bin/open", "-g", "-a", "Terminal", path])
    os.system("open -a Terminal " + path)
    os.system("open -g " + path)
