"""A tool that captures the screen without asking whether this Mac allows it."""
import subprocess


def picture(path):
    # screencapture in a comment is not a capture
    subprocess.run(["/usr/sbin/screencapture", "-x", path], check=False)


def window(number, path):
    subprocess.run(["screencapture", "-l", str(number), path], check=False)
