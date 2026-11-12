"""Read-only Accessibility attributes of another process through ctypes, for checks the driver's tree flattens: the
raw AXChildren of an element beside its AXRows, and attributes the tree does not print. It never performs an action
and never sets a value; it asks only the process named by pid."""

from __future__ import annotations

import ctypes
import ctypes.util
from typing import Any, List, Optional

_ax = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
_cf = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")

_void = ctypes.c_void_p
_cf.CFStringCreateWithCString.restype = _void
_cf.CFStringCreateWithCString.argtypes = [_void, ctypes.c_char_p, ctypes.c_uint32]
_cf.CFGetTypeID.restype = ctypes.c_ulong
_cf.CFGetTypeID.argtypes = [_void]
for name in ("CFStringGetTypeID", "CFArrayGetTypeID", "CFBooleanGetTypeID", "CFNumberGetTypeID"):
    getattr(_cf, name).restype = ctypes.c_ulong
_cf.CFArrayGetCount.restype = ctypes.c_long
_cf.CFArrayGetCount.argtypes = [_void]
_cf.CFArrayGetValueAtIndex.restype = _void
_cf.CFArrayGetValueAtIndex.argtypes = [_void, ctypes.c_long]
_cf.CFStringGetCString.restype = ctypes.c_bool
_cf.CFStringGetCString.argtypes = [_void, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
_cf.CFStringGetLength.restype = ctypes.c_long
_cf.CFStringGetLength.argtypes = [_void]
_cf.CFBooleanGetValue.restype = ctypes.c_bool
_cf.CFBooleanGetValue.argtypes = [_void]
_cf.CFNumberGetValue.restype = ctypes.c_bool
_cf.CFNumberGetValue.argtypes = [_void, ctypes.c_int, _void]
_cf.CFRetain.restype = _void
_cf.CFRetain.argtypes = [_void]
_cf.CFRelease.argtypes = [_void]
_ax.AXUIElementCreateApplication.restype = _void
_ax.AXUIElementCreateApplication.argtypes = [ctypes.c_int]
_ax.AXUIElementGetTypeID.restype = ctypes.c_ulong
_ax.AXUIElementCopyAttributeValue.restype = ctypes.c_int
_ax.AXUIElementCopyAttributeValue.argtypes = [_void, _void, ctypes.POINTER(_void)]
_ax.AXUIElementCopyActionNames.restype = ctypes.c_int
_ax.AXUIElementCopyActionNames.argtypes = [_void, ctypes.POINTER(_void)]
_ax.AXUIElementCopyAttributeNames.restype = ctypes.c_int
_ax.AXUIElementCopyAttributeNames.argtypes = [_void, ctypes.POINTER(_void)]
_ax.AXUIElementSetMessagingTimeout.restype = ctypes.c_int
_ax.AXUIElementSetMessagingTimeout.argtypes = [_void, ctypes.c_float]
_ax.AXIsProcessTrusted.restype = ctypes.c_bool

UTF8 = 0x08000100
_strings: dict = {}


def _cfstr(text: str) -> int:
    if text not in _strings:
        _strings[text] = _cf.CFStringCreateWithCString(None, text.encode(), UTF8)
    return _strings[text]


def _string(ref: int) -> str:
    size = _cf.CFStringGetLength(ref) * 4 + 1
    buffer = ctypes.create_string_buffer(size)
    return buffer.value.decode() if _cf.CFStringGetCString(ref, buffer, size, UTF8) else ""


class Element:
    """One Accessibility element, retained for the life of this object."""

    def __init__(self, ref: int, retain: bool = True):
        self.ref = _cf.CFRetain(ref) if retain else ref

    def __del__(self) -> None:
        if self.ref:
            _cf.CFRelease(self.ref)

    def _convert(self, value: int) -> Any:
        kind = _cf.CFGetTypeID(value)
        if kind == _cf.CFStringGetTypeID():
            return _string(value)
        if kind == _cf.CFBooleanGetTypeID():
            return bool(_cf.CFBooleanGetValue(value))
        if kind == _cf.CFNumberGetTypeID():
            number = ctypes.c_double()
            _cf.CFNumberGetValue(value, 13, ctypes.byref(number))  # kCFNumberDoubleType
            return number.value
        if kind == _ax.AXUIElementGetTypeID():
            return Element(value)
        if kind == _cf.CFArrayGetTypeID():
            return [self._convert(_cf.CFArrayGetValueAtIndex(value, i)) for i in range(_cf.CFArrayGetCount(value))]
        return None

    def get(self, attribute: str) -> Any:
        value = _void()
        if _ax.AXUIElementCopyAttributeValue(self.ref, _cfstr(attribute), ctypes.byref(value)) != 0 or not value.value:
            return None
        try:
            return self._convert(value.value)
        finally:
            _cf.CFRelease(value.value)

    def names(self) -> List[str]:
        value = _void()
        if _ax.AXUIElementCopyAttributeNames(self.ref, ctypes.byref(value)) != 0 or not value.value:
            return []
        try:
            return self._convert(value.value) or []
        finally:
            _cf.CFRelease(value.value)

    def actions(self) -> List[str]:
        value = _void()
        if _ax.AXUIElementCopyActionNames(self.ref, ctypes.byref(value)) != 0 or not value.value:
            return []
        try:
            return self._convert(value.value) or []
        finally:
            _cf.CFRelease(value.value)

    def elements(self, attribute: str) -> List["Element"]:
        found = self.get(attribute)
        return [e for e in found if isinstance(e, Element)] if isinstance(found, list) else []

    def role(self) -> str:
        return self.get("AXRole") or ""

    def label(self) -> str:
        return " | ".join(v for v in (self.get("AXTitle"), self.get("AXDescription")) if isinstance(v, str) and v)


def application(pid: int) -> Element:
    ref = _ax.AXUIElementCreateApplication(pid)
    _ax.AXUIElementSetMessagingTimeout(ref, 5.0)
    return Element(ref, retain=False)


def trusted() -> bool:
    return bool(_ax.AXIsProcessTrusted())


def find(root: Element, predicate, depth: int = 40) -> Optional[Element]:
    """The first element under `root` (through AXChildren, else AXRows) for which `predicate` holds."""
    stack = [(root, 0)]
    while stack:
        element, level = stack.pop()
        if predicate(element):
            return element
        if level < depth:
            kids = element.elements("AXChildren") or element.elements("AXRows")
            stack.extend((kid, level + 1) for kid in reversed(kids))
    return None
