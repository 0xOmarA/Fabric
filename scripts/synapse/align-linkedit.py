#!/usr/bin/env python3
"""Moves the symbol string table of a thin arm64 Mach-O library onto an 8-byte boundary, then signs it ad hoc.

Why: the linker of this Mac (ld-27037.1 in Xcode, ld-27106.1 in the Command Line Tools) does not pad the indirect
symbol table, so when a library has an odd number of indirect symbols its string table starts 4 bytes off the 8-byte
alignment dyld demands, and dyld refuses to load it ("mis-aligned LINKEDIT string pool"). Synapse's Rust extension,
built from source by scripts/install-synapse.sh, is such a library. rust-lld cannot stand in: it cannot read the macOS 27
SDK's .tbd stubs.

What it does: drops the code signature (codesign --remove-signature), inserts zero bytes before the string table,
moves every __LINKEDIT offset at or past it by as much, grows __LINKEDIT, and signs the result ad hoc (codesign -s -).
A library that is already aligned is left untouched.

    align-linkedit.py LIBRARY...
"""
import struct
import subprocess
import sys

MH_MAGIC_64 = 0xFEEDFACF
LC_SEGMENT_64 = 0x19
LC_SYMTAB = 0x2
LC_DYSYMTAB = 0xB
LC_CODE_SIGNATURE = 0x1D
# Load commands that are a linkedit_data_command: (cmd, cmdsize, dataoff, datasize).
LINKEDIT_DATA = {0x1D, 0x1E, 0x26, 0x29, 0x2B, 0x2E, 0x80000033, 0x80000034}
LC_DYLD_INFO = {0x22, 0x80000022}
PAGE = 0x4000


def load_commands(data):
    magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IiiIIIII", data, 0)
    if magic != MH_MAGIC_64:
        raise SystemExit("not a thin 64-bit Mach-O file")
    offset = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, offset)
        yield cmd, offset, size
        offset += size


def string_table_offset(data):
    for cmd, at, _ in load_commands(data):
        if cmd == LC_SYMTAB:
            return struct.unpack_from("<I", data, at + 16)[0]
    raise SystemExit("no LC_SYMTAB")


def shift(data, at, field, start, pad):
    value = struct.unpack_from("<I", data, at + field)[0]
    if value >= start and value != 0:
        struct.pack_into("<I", data, at + field, value + pad)


def align(path):
    data = bytearray(open(path, "rb").read())
    start = string_table_offset(data)
    if start % 8 == 0:
        return False
    if any(cmd == LC_CODE_SIGNATURE for cmd, _, _ in load_commands(data)):
        subprocess.run(["codesign", "--remove-signature", path], check=True)
        data = bytearray(open(path, "rb").read())
        start = string_table_offset(data)
    pad = 8 - start % 8
    for cmd, at, _ in load_commands(data):
        if cmd == LC_SEGMENT_64 and data[at + 8 : at + 24].rstrip(b"\0") == b"__LINKEDIT":
            fileoff, filesize = struct.unpack_from("<QQ", data, at + 40)
            vmsize = struct.unpack_from("<Q", data, at + 32)[0]
            filesize += pad
            vmsize = max(vmsize, (filesize + PAGE - 1) // PAGE * PAGE)
            struct.pack_into("<Q", data, at + 32, vmsize)
            struct.pack_into("<Q", data, at + 48, filesize)
        elif cmd == LC_SYMTAB:
            struct.pack_into("<I", data, at + 16, start + pad)
        elif cmd == LC_DYSYMTAB:
            for field in (32, 40, 48, 56, 64, 72):
                shift(data, at, field, start, pad)
        elif cmd in LINKEDIT_DATA:
            shift(data, at, 8, start, pad)
        elif cmd in LC_DYLD_INFO:
            for field in (8, 16, 24, 32, 40):
                shift(data, at, field, start, pad)
    data[start:start] = b"\0" * pad
    with open(path, "wb") as file:
        file.write(data)
    subprocess.run(["codesign", "-s", "-", "-f", path], check=True, capture_output=True)
    return True


if __name__ == "__main__":
    for library in sys.argv[1:]:
        print(("aligned " if align(library) else "already aligned ") + library)
