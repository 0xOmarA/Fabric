# Quartz.CGEventPost(Quartz.kCGHIDEventTap, event) in a comment posts nothing; neither does import pyautogui.
import Quartz
import pyautogui
from pynput import keyboard


def press(event):
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)
