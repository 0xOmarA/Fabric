import kit


def shot(number, raw):
    return kit.run(["/usr/sbin/screencapture", "-x", "-o", f"-l{number}", str(raw)], check=False)
