# Quartz.CGEventPost(Quartz.kCGHIDEventTap, event) in a comment posts nothing.
import Quartz


def press(event):
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)
